# AiTerm hook transport schema: 1. Sourced only from the bundle by its sibling scripts.
# No Python, external stat, discovery, proxy or TCP fallback on a status-line tick.
aiterm_post() {
  local socket_path="$1" route="$2" deadline="$3"
  local root_path="${socket_path:h:h}" runtime_path="${socket_path:h}"
  local -A info
  [[ "$socket_path" == /* ]] || return 1
  case "$route" in
    /hook/claude|/hook/codex|/hook/agy|/hook/pi|/statusline|/statusline/agy) ;;
    *) return 1 ;;
  esac
  zmodload zsh/stat 2>/dev/null || return 1
  zstat -L -H info "$root_path" 2>/dev/null || return 1
  (( info[uid] == EUID && (info[mode] & 8#170000) == 8#40000 && (info[mode] & 8#22) == 0 )) || return 1
  zstat -L -H info "$runtime_path" 2>/dev/null || return 1
  (( info[uid] == EUID && (info[mode] & 8#170000) == 8#40000 && (info[mode] & 8#77) == 0 )) || return 1
  zstat -L -H info "$socket_path" 2>/dev/null || return 1
  (( info[uid] == EUID && (info[mode] & 8#170000) == 8#140000 && (info[mode] & 8#77) == 0 )) || return 1
  /usr/bin/curl -q --noproxy '*' --proxy '' --proto '=http' --unix-socket "$socket_path" \
    -s -f -m "$deadline" -X POST -H 'Content-Type: application/json' -H 'X-AiTerm-Hook: 1' \
    -H "X-AiTerm-iTerm-Session: ${ITERM_SESSION_ID:-}" -H 'Expect:' --data-binary @- "http://localhost$route"
}
