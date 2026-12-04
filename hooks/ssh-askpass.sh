#!/bin/zsh -f
# AiTerm's SSH_ASKPASS for a password SSH connection (SSHTunnels). It answers ssh's password prompt, the one
# ending in "password:" (trailing whitespace and case aside), with the password AiTerm put in this ssh's own
# environment, never on a command line. Any other prompt, an unknown host key's yes/no or a keyboard-interactive
# code, gets no output and a non-zero exit: ssh takes that as a refusal and the connection fails.
set -u
prompt="${1-}"
while [[ "$prompt" == *[[:space:]] ]]; do prompt="${prompt%?}"; done
[[ "${prompt:l}" == *password: ]] || exit 1
[[ -n "${AITERM_SSH_PASSWORD-}" ]] || exit 1
print -r -- "$AITERM_SSH_PASSWORD"
