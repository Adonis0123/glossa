#!/usr/bin/env bash
# scripts/preview.sh [scene] [--dark] [--snapshot <absolute output prefix>]
# A live preview watches Sources once per second. Close with Ctrl-C. A failed
# build leaves the last working window open. --snapshot renders and exits.
set -euo pipefail
cd "$(dirname "$0")/.."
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
tmp="$(mktemp -d)"
lease=""
waiter=""
close_preview() {
    if [[ -n "$lease" ]]; then
        rm -f "$lease"
        wait "$waiter" || true
        lease=""
    fi
}
trap 'close_preview; rm -rf "$tmp"' EXIT
trap 'exit 130' INT TERM
export GLOSSA_DEBUG_SCENE="$scene" GLOSSA_DEBUG_DARK="$dark"
unset GLOSSA_PREVIEW_OUTPUT GLOSSA_PREVIEW_LEASE
build_preview() {
    swift build -j 4 || return 1
    local bin
    bin="$(swift build --show-bin-path)" || return 1
    dir="$(mktemp -d "$tmp/XXXXXX")" || return 1
    app="$dir/GlossaPreview.app"
    scripts/preview-bundle.sh pack "$app" "$bin"
}
if [[ -n "$output" ]]; then
    [[ "$output" == /* ]] || { echo "Use an absolute output prefix." >&2; exit 64; }
    build_preview
    GLOSSA_PREVIEW_OUTPUT="$output" scripts/preview-bundle.sh open "$app"
    [[ -f "$output-0-0.png" ]] || { echo "No preview image found. Check $output.err" >&2; exit 1; }
    exit 0
fi
while true; do
    touch "$tmp/stamp"
    if build_preview; then
        close_preview
        lease="$dir/active"
        touch "$lease"
        GLOSSA_PREVIEW_LEASE="$lease" scripts/preview-bundle.sh open "$app" &
        waiter=$!
        echo "Previewing $scene. Press Ctrl-C to stop."
    else
        echo "Build failed. Waiting for the next change." >&2
    fi
    while [[ -z "$(find Sources -name '*.swift' -newer "$tmp/stamp" -print -quit)" ]]; do
        [[ -z "$lease" ]] || touch "$lease"
        sleep 1
    done
done
