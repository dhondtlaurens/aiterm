# SSH connections on a project

A project can now list SSH connections and switch each one on and off from its heading: a tunnel to
a test or production system no longer needs a terminal kept open by hand.

**This release updates your workspace, and an earlier AiTerm must not open it again.** Projects gain
an empty list of SSH connections on the first launch, and an earlier build refuses the updated file.
To go back anyway, quit AiTerm, put the copy kept before the update in place of `state.json` (both in
`~/Library/Application Support/AiTerm/`; the copy is `state.json.before-update-` followed by the
format you updated from, `3.0.0` from 3.5 or 3.6) and open the earlier version; changes made since the
update are lost.

## Set one up

1. Put the host in `~/.ssh/config` as you would for a terminal: its `HostName`, `User`,
   `LocalForward`s and any `ProxyJump` stay there.
2. Right-click the project's heading, choose **Edit Project…** and **Add Connection** under
   **SSH connections**. Give it a short name (`dev`, `acc`, `prd`), pick the host, and choose how it
   signs in: **SSH config** (your keys and agent, as configured) or **Password**, which is kept in the
   Keychain.
3. Accept a new host's key once in a terminal (`ssh <host>`): AiTerm never answers a host-key
   question, so an unknown key fails the connection.

## Use it

- Each connection is a chip on the heading, left of the Jira badge: a ring while off, a dashed ring
  while connecting, a green disc while on. Click to switch it. Past three, the rest are behind a
  `+n` chip; the heading's context menu lists them all, checked while on.
- A connection that fails shows an amber ring; rest the pointer on it for ssh's reason.
- Every connection starts off when AiTerm opens, nothing reconnects by itself, and quitting AiTerm
  ends every tunnel. After a crash, the next launch ends any it left running.
