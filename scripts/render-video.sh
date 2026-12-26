#!/bin/zsh
# Compile the native tour and render the film. See video/README.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec "${PYTHON:-python3}" "$ROOT/video/render.py" "$@"
