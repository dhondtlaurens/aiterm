#!/bin/zsh
# scripts/compat-check.sh [--fresh] [--redo claude,…] [claude,codex,agy,pi] — update Claude Code, Codex, Antigravity
# and PI: does AiTerm still work with it? Run from a worktree with iTerm2 open; it takes several minutes, opens iTerm2 windows
# and spends a little of each CLI's quota on its cheapest model. Never part of the gate.
#
#   0. Checks latest releases, updates outdated CLIs, and pins fresh launches to checked binaries.
#      Any missing CLI, failed lookup/update or version mismatch stops before capture.
#   1. Captures each CLI live (daemon/tools/compat_capture.py): its hooks, status line, session and
#      transcript files, model lists, --help and headless answers, scrubbed of anything private, into
#      daemon/tests/fixtures/compat/<agent>/ in place of the last capture.
#   2. Runs the delivery check for Claude Code, Codex and Antigravity, which writes Messaging's verdict
#      for the versions installed, and reads that verdict back: its exit code says nothing.
#   3. Runs the contract suites over the captures: tests/test_compat_captures.py and the Swift
#      CompatContractTests and CompatTranscriptTests.
#   4. Only when all three passed, records each CLI's major and minor in compat/verified.json, which
#      the app bundles for each Settings › Agents card's line.
#
# A capture or delivery check that passed is kept in build/compat-check/state.json and not run again
# while the CLI's version and what AiTerm installs or drives it with are the same
# (compat_capture.CAPTURE_INPUTS, DELIVERY_INPUTS): after a failure, a rerun checks only what failed.
# --redo names CLIs to check again whatever passed (a capture the contract suites blame on the CLI's
# own luck); --fresh checks every one again. The contract suites always run.
#
# It commits nothing: review the capture's diff (what the CLI changed) and commit it with the list.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ALL="claude,codex,agy,pi"
redo=""
while (( $# )); do
    case "$1" in
        --fresh) redo="$ALL"; shift ;;
        --redo) [[ $# -ge 2 ]] || { print -u2 "--redo needs a comma-separated list"; exit 2; }; redo="${redo:+$redo,}$2"; shift 2 ;;
        -*) print -u2 "Unknown option $1"; exit 2 ;;
        *) break ;;
    esac
done
AGENTS="${1:-$ALL}"
state="$ROOT/build/compat-check/state.json"
PY="$ROOT/daemon/.venv/bin/python"
[[ -x "$PY" ]] || { print -u2 "No daemon venv at $ROOT/daemon/.venv: run scripts/test.sh daemon once to create it"; exit 2; }
work="$(mktemp -d -t aiterm-compat-check)"
trap 'rm -rf "$work"' EXIT
versions="$work/versions.json"
since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
failed=()

print "0/4 Checking latest versions of $AGENTS"
(cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_preflight --agents "$AGENTS" --bin "$work/bin")
export AITERM_COMPAT_BIN="$work/bin"

print "1/4 Capturing $AGENTS"
(cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_capture capture --agents "$AGENTS" --written "$versions" \
    --state "$state" --redo "$redo") \
    || failed+=("capture")
[[ -s "$versions" ]] || { print -u2 "Nothing was captured."; exit 1; }

# The CLIs the delivery check covers among those captured (aitermd.models.MESSAGING_CHECKED), less
# those it passed for in an earlier run.
full="$(cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -c 'from aitermd.models import MESSAGING_CHECKED; print(" ".join(MESSAGING_CHECKED))')"
messaged=()
for agent in ${=full}; do
    if [[ ",$AGENTS," == *",$agent,"* ]]; then messaged+=("$agent"); fi
done
if (( ${#messaged} )); then
    pending="$(cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_capture delivery-pending --versions "$versions" \
        --state "$state" --redo "$redo")"
    if [[ -n "$pending" ]]; then
        print "2/4 Delivery check for ${pending//,/, }"
        (cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.delivery_check --agents "$pending" --skip-iterm --write) \
            || failed+=("delivery check")
    else
        print "2/4 Delivery check: every CLI passed it in an earlier run"
    fi
    (cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_capture gate --versions "$versions" --since "$since" \
        --policy "$HOME/Library/Application Support/AiTerm/delivery-policy.json" --state "$state" --redo "$redo") \
        || failed+=("messaging")
else
    print "2/4 No CLI captured that AiTerm messages"
fi

print "3/4 Contract suites"
(cd "$ROOT/daemon" && env -u PYTHONPATH "$ROOT/daemon/.venv/bin/pytest" -q tests/test_compat_captures.py) || failed+=("daemon contract")
"$ROOT/scripts/test.sh" swift -- --filter 'Compat(Contract|Transcript)Tests' || failed+=("Swift contract")

if (( ${#failed} )); then
    print -u2 "4/4 Not verified: ${(j:, :)failed} failed. compat/verified.json is unchanged."
    print -u2 "What passed is kept: run it again to check only what failed (--redo <cli> or --fresh to check more)."
    print -u2 "The capture's diff shows what the CLI changed: git diff --stat daemon/tests/fixtures/compat"
    exit 1
fi
(cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_capture verified --versions "$versions")
print "4/4 Verified: $(cat "$versions" | tr -d '\n ')"
git -C "$ROOT" diff --stat -- daemon/tests/fixtures/compat compat/verified.json
print "Review the diff, then commit the captures with compat/verified.json."
