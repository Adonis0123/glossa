#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

python3 scripts/check-agent-rules.py
python3 scripts/check-prepush.py
if [[ "${1:-}" == "--full" ]]; then
    jobs="${GLOSSA_SWIFT_JOBS:-2}"
    [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid GLOSSA_SWIFT_JOBS='$jobs': expected an integer >= 1." >&2; exit 64; }
    swift build -j "$jobs"
    python3 scripts/check-test-budget.py -j "$jobs"
fi
