# Native confirmation for user decisions

Actions referred to you now require **Approve Once** in AiTerm’s **Review Decisions…** panel.
The panel shows the exact command and directory, worker question and reply, or stage Done
criteria and completion evidence. Agent-reported chat answers remain bookkeeping and cannot
approve an action. Ordinary chat questions still work.

Approvals authorize one matching request. Changed authority, pause, withdrawal and restart
clear them. Not Now, Return, Escape and close dismiss safely; the heading menu reopens the list.
Decline remains explicit until you reconsider. A pending decision does not hold a tool request
open, and native approval itself performs no action.

The 3.0.0 workspace update adds native decision records and launch-policy evidence. Legacy
answers gain no approval, and old Operator chats must close, revoke and reopen before serving
actions. Legacy close/revoke does not depend on the replacement CLI and may finish while
paused; pause still prevents an automatic replacement launch. Resolve unsent input or extra
tabs, or close the legacy window yourself if safe cleanup cannot finish.
Claude Code 2.1.295 or newer is required for the fail-closed shell hook. Missing or
malformed app/helper gate decisions now deny.

After the workspace update, an older AiTerm build cannot open it. The pre-update file is kept
beside the workspace as a versioned backup.

If Claude Code is older than 2.1.295, update it before using the Operator. This required CLI
upgrade makes this a major release under the project’s release policy.
