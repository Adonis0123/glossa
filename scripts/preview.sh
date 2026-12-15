#!/usr/bin/env bash
# scripts/preview.sh [scene] [--dark] [--snapshot <absolute output prefix>]
# A live preview watches Sources once per second. Close with Ctrl-C. A failed
# build leaves the last working window open. --snapshot renders and exits.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"
scene=onboarding
dark=0
output=""
while (( $# )); do
    case "$1" in
        --dark) dark=1 ;;
        --snapshot) output="${2:?Missing output prefix}"; shift ;;
        *) scene="$1" ;;
    esac
    shift
done
if [[ ! "$scene" =~ ^[[:alnum:]_-]+$ ]] || ! grep -Fq "\"$scene\"" Sources/Glossa/AppDelegate.swift; then
    echo "Unknown preview scene." >&2
    exit 64
fi
raw_tmp="$(mktemp -d)" || exit 1
[[ -n "$raw_tmp" && -d "$raw_tmp" ]] || { echo "Failed to create temporary directory." >&2; exit 1; }
tmp="$(cd "$raw_tmp" && pwd -P)" || exit 1
[[ -n "$tmp" && "$tmp" != "/" && "$tmp" != "$ROOT" && "$tmp" != "$ROOT/"* ]] \
    || { echo "Refusing unsafe temporary directory: $tmp" >&2; exit 1; }
lease=""
generation=0
heartbeat_pid=""
stop_heartbeat() {
    if [[ -n "${heartbeat_pid:-}" ]]; then
        kill "$heartbeat_pid" 2>/dev/null || true
        wait "$heartbeat_pid" 2>/dev/null || true
        heartbeat_pid=""
    fi
}
start_heartbeat() {
    local target="$1" parent_pid="$$"
    stop_heartbeat
    # Keep the live preview lease fresh during slow builds/signing; exit promptly if preview.sh dies.
    python3 - "$target" "$parent_pid" <<'PY' &
import os, signal, sys, time

path = sys.argv[1]
parent_pid = int(sys.argv[2])
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
signal.signal(signal.SIGINT, lambda *_: sys.exit(0))

def parent_alive():
    if os.getppid() != parent_pid:
        return False
    try:
        os.kill(parent_pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True

while os.path.exists(path) and parent_alive():
    try:
        os.utime(path, None)
    except OSError:
        break
    for _ in range(8):
        time.sleep(0.5)
        if not os.path.exists(path) or not parent_alive():
            sys.exit(0)
PY
    heartbeat_pid=$!
}
close_preview() {
    stop_heartbeat
    if [[ -n "$lease" ]]; then
        rm -f "$lease"
        lease=""
    fi
}
cleanup() {
    close_preview
    if [[ -n "${tmp:-}" && "$tmp" != "/" && "$tmp" != "$ROOT" && "$tmp" != "$ROOT/"* && -d "$tmp" ]]; then
        rm -rf "$tmp"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM
export GLOSSA_DEBUG_SCENE="$scene" GLOSSA_DEBUG_DARK="$dark"
unset GLOSSA_PREVIEW_OUTPUT GLOSSA_PREVIEW_LEASE GLOSSA_PREVIEW_BATCH GLOSSA_PREVIEW_EXPECTED_FINGERPRINT
if [[ -n "$output" ]]; then
    [[ "$output" == /* ]] || { echo "Use an absolute output prefix." >&2; exit 64; }
    app="$ROOT/build/.preview-cache.noindex/current/GlossaPreview.app"
    swift build -j 4
    bin="$(swift build --show-bin-path)"
    GLOSSA_PREVIEW_OUTPUT="$output" scripts/preview-bundle.sh run "$app" "$bin"
    [[ -f "$output-0-0.png" ]] || { echo "No preview image found. Check $output.err" >&2; exit 1; }
    exit 0
fi
app="$ROOT/build/.preview-cache.noindex/live/GlossaPreview.app"
while true; do
    touch "$tmp/stamp"
    staged_dir="$tmp/staged"
    staged_app="$staged_dir/GlossaPreview.app"
    rm -rf "$staged_dir"
    mkdir -p "$staged_dir"
    if swift build -j 4 \
        && bin="$(swift build --show-bin-path)" \
        && scripts/preview-bundle.sh pack "$staged_app" "$bin" \
        && staged_fp="$(cat "$staged_app.fingerprint")" \
        && scripts/preview-bundle.sh promote "$app" "$staged_app"; then
        close_preview
        generation=$((generation + 1))
        lease="$tmp/active-$generation"
        touch "$lease"
        if GLOSSA_PREVIEW_LEASE="$lease" GLOSSA_PREVIEW_EXPECTED_FINGERPRINT="$staged_fp" \
            scripts/preview-bundle.sh open "$app"; then
            start_heartbeat "$lease"
            echo "Previewing $scene. Press Ctrl-C to stop."
        else
            rm -f "$lease"
            lease=""
            echo "Failed to launch preview. Waiting for the next change." >&2
        fi
    else
        echo "Build or pack failed. Waiting for the next change." >&2
    fi
    rm -rf "$staged_dir"
    while [[ -z "$(find Sources -name '*.swift' -newer "$tmp/stamp" -print -quit)" ]]; do
        sleep 1
    done
done
