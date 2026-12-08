#!/bin/zsh -f
# AiTerm hook command schema: 2. The endpoint and route are explicit installed arguments.
# Optional 4th argument "session" marks a per-session bundle hook; global hooks yield when AITERM_SESSION_BUNDLE=1.
if [ "${AITERM_SESSION_BUNDLE:-}" = "1" ] && [ "${4:-}" != "session" ]; then
  exit 0
fi
source "${0:A:h}/hook-transport.sh" || exit 1
aiterm_post "$1" "$2" "${3:-2}"
