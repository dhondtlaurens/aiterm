#!/bin/zsh -f
# AiTerm status-line schema: 2. Forward to the private helper with a 300 ms curl budget.
# Claude posts in the background; agy posts before printing, since it can stop the process group.
# The person's own status line always receives the original input, including on helper failure.
set -u
IFS= read -r -d '' INPUT || true
SUPPORT="$HOME/Library/Application Support/AiTerm"
if source "${0:A:h}/hook-transport.sh" 2>/dev/null; then
  printf '%s' "$INPUT" | aiterm_post "$SUPPORT/helper/hooks.sock" /statusline/agy 0.3 >/dev/null 2>&1
fi
ORIG_FILE="$SUPPORT/statusline-original-agy.cmd"
if [ -f "$ORIG_FILE" ]; then
  ORIG_CMD="$(<"$ORIG_FILE")" 2>/dev/null
  if [ -n "$ORIG_CMD" ]; then printf '%s' "$INPUT" | /bin/sh -c "$ORIG_CMD"; exit $?; fi
fi
exit 0
