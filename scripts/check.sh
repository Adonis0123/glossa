#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

python3 scripts/check-agent-rules.py
python3 scripts/check-prepush.py
if [[ "${1:-}" == "--full" ]]; then
    swift build
    python3 scripts/check-test-budget.py
fi
