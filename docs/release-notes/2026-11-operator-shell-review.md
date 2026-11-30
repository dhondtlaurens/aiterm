# Operator shell review protection

This change ships in a **major release**, as required by the repository's release workflow for
changes that require upgrade actions. The shipping step chooses the concrete version.

## Activate the protection after upgrading

1. Update Claude Code to 2.1.295 or later if needed.
2. Close the Operator chat's iTerm window.
3. Choose its Operator row to reopen it. A later wake can also reopen the chat.

A chat left running from an earlier version can retain its old shell hook until it is relaunched
or normally renewed. Until then, a failure to reach the daemon can still bypass that old hook.
The new hook blocks connection failures, invalid responses and timeouts. Updating a settings file
beside an old process does not establish that it loaded the new hook.

## What changes

The Operator defers a shell command when its configured reviewer fails or cannot give a clear
answer. Retry after the reviewer recovers. Pending user questions stay pending, expired replies
cannot approve a later request, and revoked authority still denies. Verified ordinary reads and
hard denials keep their existing behavior.

Saving Settings from its Operator tab while the Oracle toggle shows Off explicitly chooses unchecked execution
for other eligible commands, including when you changed only the model or standing instructions.
Confirming the unchanged Off setting also saves the choice; an unrelated tab's Save does not.
A missing reviewer or unreadable settings does not make that choice. Unanswered user questions
and hard denials still block.

The saved workspace format is unchanged.
