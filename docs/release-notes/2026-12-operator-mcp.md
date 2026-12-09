# Multi-harness Operator and worker MCP reporting

The Operator can now run on Codex (`0.174.0` or newer) as well as Claude Code (`2.1.295` or newer),
with per-session MCP injection, generation-scoped credentials, and a fail-closed shell/tool gate.
Operator workers on Claude Code, Codex, and Antigravity also receive a parent-PID-authenticated
AiTerm MCP tool (`worker_report`) for sending structured questions and turn summaries directly to
AiTerm while keeping transcript reading as automatic fallback.

**This release updates your workspace, and an earlier AiTerm must not open it again.** Saved
Operator sessions record which agent owns their chat window (`3.12.0`), and active worker MCP
reports can be stored on signal tasks across restarts; an earlier build refuses the updated file.
To go back anyway, quit AiTerm, put the copy kept before the update in place of `state.json` (both
in `~/Library/Application Support/AiTerm/`; the copy is `state.json.before-update-` followed by the
format you updated from, `3.7.0` from 3.7–3.11) and open the earlier version; changes made since
the update are lost.

## Choosing the Operator’s agent

- Open **Settings › Operator** to pick **Claude Code** or **Codex**, along with its model and
  reasoning.
- Switching the Operator’s agent while a chat is open closes the previous chat, revokes its
  generation token, and opens a fresh chat on the chosen agent.
- On Codex, the first Operator launch prompts once to trust AiTerm’s fail-closed `PreToolUse`
  hook; choose **Trust all and continue**. Renewals keep the same hook signature and do not prompt
  again.
