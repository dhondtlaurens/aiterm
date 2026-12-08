#!/bin/zsh
# scripts/compat-check.sh [--fresh] [--redo claude,…] [--judge-only] [claude,codex,agy,pi] — update Claude Code, Codex,
# Antigravity and PI: does AiTerm still work with each, feature by feature? Run from a worktree with iTerm2 open; it takes
# several minutes, opens iTerm2 windows and spends a little of each CLI's quota on its cheapest model. Never part of the gate.
#
#   0. Checks latest releases, updates outdated CLIs, and pins fresh launches to checked binaries.
#      Any missing CLI, failed lookup/update or version mismatch stops before capture.
#   1. Captures each CLI live (daemon/tools/compat_capture.py): its hooks, status line, session and
#      transcript files, model lists, --help and headless answers, scrubbed of anything private, into
#      daemon/tests/fixtures/compat/<agent>/ in place of the last capture. Each capture's outcome and
#      each of its scripted turns' are recorded for the matrix.
#   2. Runs the delivery check for Claude Code, Codex and Antigravity, which writes Messaging's verdict
#      for the versions installed, and reads that verdict back: its exit code says nothing.
#   3. Runs the contract suites over the captures: tests/test_compat_captures.py, then the Swift
#      CompatContractTests and CompatTranscriptTests once per CLI (AITERM_COMPAT_AGENT), each run
#      writing its results.
#   4. Judges each CLI's capabilities (compat/capabilities.json) from all of it in a matrix
#      (daemon/tools/compat_matrix.py; build/compat-check/matrix.json), then records in
#      compat/verified.json the major and minor of each CLI whose row holds no failure, which the app
#      bundles for each Settings › Agents card's line. One CLI's failure never blocks another's.
#
# A capture or delivery check that passed is kept in build/compat-check/state.json and not run again
# while the CLI's version and what AiTerm installs or drives it with are the same
# (compat_capture.CAPTURE_INPUTS, DELIVERY_INPUTS): after a failure, a rerun checks only what failed.
# --redo names CLIs to check again whatever passed (a capture the contract suites blame on the CLI's
# own luck); --fresh checks every one again. The contract suites always run.
#
# --judge-only runs steps 3 and 4 alone over the captures on disk, as they are: no CLI is updated or
# captured, no delivery check runs, and compat/verified.json is never written. It is how an edited
# capture is judged, and how a reader fixed after a failure is checked without a capture.
#
# It commits nothing: review the capture's diff (what the CLI changed) and commit it with the list.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ALL="claude,codex,agy,pi"
redo=""
judge_only=0
while (( $# )); do
    case "$1" in
        --fresh) redo="$ALL"; shift ;;
        --redo) [[ $# -ge 2 ]] || { print -u2 "--redo needs a comma-separated list"; exit 2; }; redo="${redo:+$redo,}$2"; shift 2 ;;
        --judge-only) judge_only=1; shift ;;
        -*) print -u2 "Unknown option $1"; exit 2 ;;
        *) break ;;
    esac
done
AGENTS="${1:-$ALL}"
# A misspelt name must stop the run, not leave an earlier pass standing for the CLI meant.
for name in ${(s:,:)redo} ${(s:,:)AGENTS}; do
    [[ ",$ALL," == *",$name,"* ]] || { print -u2 "Unknown CLI $name: expected some of $ALL"; exit 2; }
done
out="$ROOT/build/compat-check"
state="$out/state.json"
PY="$ROOT/daemon/.venv/bin/python"
[[ -x "$PY" ]] || { print -u2 "No daemon venv at $ROOT/daemon/.venv: run scripts/test.sh daemon once to create it"; exit 2; }
work="$(mktemp -d -t aiterm-compat-check)"
trap 'rm -rf "$work"' EXIT
installed="$work/installed.json"
since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
mkdir -p "$out"
# Results from an earlier run must never stand in for this one's.
rm -f "$out/python.json" "$out"/swift-*.xml(N) "$out/matrix.json"

if (( judge_only )); then
    print "Judging the captures on disk: no update, capture or delivery check, and compat/verified.json is left as it is"
else
    print "0/4 Checking latest versions of $AGENTS"
    (cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_preflight --agents "$AGENTS" --bin "$work/bin" --versions "$installed")
    export AITERM_COMPAT_BIN="$work/bin"

    print "1/4 Capturing $AGENTS"
    (cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_capture capture --agents "$AGENTS" \
        --state "$state" --redo "$redo") \
        || print -u2 "Not every capture passed: the matrix shows which, and their contract cells as stale."

    # The CLIs the delivery check covers among those installed (aitermd.agents.harnesses.MESSAGING_CHECKED), less
    # those it passed for in an earlier run: it drives the installed CLI, whether or not its capture
    # passed. The matrix reads its verdict; `gate` records a pass.
    full="$(cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -c 'from aitermd.agents.harnesses import MESSAGING_CHECKED; print(" ".join(MESSAGING_CHECKED))')"
    messaged=()
    for agent in ${=full}; do
        if [[ ",$AGENTS," == *",$agent,"* ]]; then messaged+=("$agent"); fi
    done
    if (( ${#messaged} )); then
        pending="$(cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_capture delivery-pending --versions "$installed" \
            --state "$state" --redo "$redo")"
        if [[ -n "$pending" ]]; then
            print "2/4 Delivery check for ${pending//,/, }"
            (cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.delivery_check --agents "$pending" --skip-iterm --write) || true
        else
            print "2/4 Delivery check: none due (each messaged CLI passed it in an earlier run)"
        fi
        (cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_capture gate --versions "$installed" --since "$since" \
            --policy "$HOME/Library/Application Support/AiTerm/delivery-policy.json" --state "$state" --redo "$redo") || true
    else
        print "2/4 No CLI selected that AiTerm messages"
    fi
fi

print "3/4 Contract suites"
python_exit=0
(cd "$ROOT/daemon" && env -u PYTHONPATH AITERM_COMPAT_RESULTS="$out/python.json" "$ROOT/daemon/.venv/bin/pytest" -q \
    tests/test_compat_captures.py) || python_exit=$?
swift=()
for agent in ${(s:,:)AGENTS}; do
    code=0
    # swift-testing writes its xUnit beside the path given, as <name>-swift-testing.xml.
    AITERM_COMPAT_AGENT="$agent" "$ROOT/scripts/test.sh" swift -- --filter 'Compat(Contract|Transcript)Tests' \
        --xunit-output "$out/swift-$agent.xml" || code=$?
    swift+=(--swift "$agent=$out/swift-$agent-swift-testing.xml" --swift-exit "$agent=$code")
done

print "4/4 Capability matrix"
matrix=(--agents "$AGENTS" --since "$since" --python "$out/python.json" --python-exit "$python_exit" "${swift[@]}")
if (( judge_only )); then
    (cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_matrix matrix --judge-only "${matrix[@]}")
    exit $?
fi
(cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_matrix matrix "${matrix[@]}" --versions "$installed" --state "$state" \
    --policy "$HOME/Library/Application Support/AiTerm/delivery-policy.json") || true
verdict=0
(cd "$ROOT/daemon" && env -u PYTHONPATH "$PY" -m tools.compat_matrix verified --matrix "$out/matrix.json") || verdict=$?
git -C "$ROOT" diff --stat -- daemon/tests/fixtures/compat compat/verified.json
if (( verdict )); then
    print -u2 "What passed is kept: run it again to check only what failed (--redo <cli> or --fresh to check more)."
    print -u2 "The capture's diff shows what the CLI changed: git diff --stat daemon/tests/fixtures/compat"
    exit 1
fi
print "Review the diff, then commit the captures with compat/verified.json."
