#!/usr/bin/env bash
# Capture Glossa's debug windows, in both appearances. No screen access or live accounts.
# Usage: scripts/screenshots.sh [--before <git-ref>] [scene ...]
# Set GLOSSA_DEBUG_LANGUAGE to en or zh-Hans for a display-language override on supported builds.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
BEFORE=""
if [[ "${1:-}" == "--before" ]]; then BEFORE="${2:?Missing ref}"; shift 2; fi
if [[ $# -gt 0 ]]; then
    SCENES=("$@")
else
    SCENES=(hover wideHover input inputResult inputSlow inputError edit long slow term chatGPTSlow chatGPTError fallback languagePack noText emptyCapture
            region regionSelection captured image imageText imageEdit imageSingle imageSlow imageEmpty imageError
            regionText regionTextSelection ticket pick pickSelected pickText pickCopied pickEmpty pickError pickSlow
            settings shortcuts noShortcuts screenshots engines privacy updates onboarding onboardingReady onboardingDisk)
fi

OUT="$ROOT/build/screenshots"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$OUT"
unset GLOSSA_DEBUG_IMAGE GLOSSA_DEBUG_REAL_OCR GLOSSA_DEBUG_REAL_TRANSLATION GLOSSA_DEBUG_COMPACT
unset GLOSSA_PREVIEW_LEASE GLOSSA_DEBUG_ENGINE
# Older snapshots can lack the debug-only renderer. Instrument the temporary source
# archive at the existing debug scene hook, without touching the checked-out files.
prepare_reference() {
    local commit delegate
    commit="$(git rev-parse --verify --end-of-options "$BEFORE^{commit}")"
    mkdir -p "$TMP/reference"
    git archive "$commit" | tar -x -C "$TMP/reference"
    delegate="$TMP/reference/Sources/Glossa/AppDelegate.swift"
    if ! grep -q 'PreviewSnapshots.scheduleIfRequested()' "$delegate"; then
        cp Sources/Glossa/PreviewSnapshots.swift "$TMP/reference/Sources/Glossa/"
        local entry="$TMP/reference/Sources/Glossa/main.swift"
        awk '/^MainActor.assumeIsolated/ {
            print "guard getppid() == 1, Bundle.main.bundleIdentifier == \"io.github.adonis0123.glossa.preview\","
            print "      ProcessInfo.processInfo.environment[\"GLOSSA_STUBS\"] == \"1\" else { exit(64) }"
        } { print }' "$entry" > "$TMP/entry.swift"
        grep -q 'guard getppid()' "$TMP/entry.swift" || { echo "No safe launch hook" >&2; return 1; }
        mv "$TMP/entry.swift" "$entry"
        awk '
            /statusItem = makeStatusItem/ { next }
            /window.showWindow\(nil\)/ { print "        if PreviewSnapshots.stage(window.window) { return }" }
            { print }
            /func bringToFront\(_ window: NSWindow\)/ { print "        if PreviewSnapshots.stage(window) { return }" }
            /^[[:space:]]+runDebugScene\(\)$/ { print "        PreviewSnapshots.scheduleIfRequested()" }
        ' "$delegate" > "$TMP/instrumented.swift"
        local panel="$TMP/reference/Sources/Glossa/PopoverPanel.swift"
        awk '/panel.orderFrontRegardless/ { print "        if PreviewSnapshots.stage(panel) { return }" } { print }' \
            "$panel" > "$TMP/staged.swift"
        mv "$TMP/staged.swift" "$panel"
        grep -q 'PreviewSnapshots.scheduleIfRequested()' "$TMP/instrumented.swift" || {
            echo "No debug scene hook in $BEFORE" >&2; return 1
        }
        mv "$TMP/instrumented.swift" "$delegate"
    fi
    (cd "$TMP/reference" && swift build -j 4)
}

capture() {
    local app="$1" tag="$2" dark="$3" delay="$4" file index=0
    local prefix="$TMP/$tag"
    GLOSSA_PREVIEW_OUTPUT="$prefix" GLOSSA_PREVIEW_TIMES="$delay" GLOSSA_DEBUG_DARK="$dark" \
        scripts/preview-bundle.sh open "$app"
    if ! grep -Eq '^Preview launch .*\.preview pid=[0-9]+ ppid=1$' "$prefix.log"; then
        echo "No independent preview launch for $tag" >&2
        exit 1
    fi
    for file in "$prefix"-0-*.png; do
        [[ -f $file ]] || continue
        mv "$file" "$OUT/$tag-$index.png"
        index=$((index + 1))
    done
    if [[ "$index" == 0 ]]; then
        echo "No window for $tag" >&2
        tail -10 "$prefix.log" >&2
        return 1
    fi
    echo "$tag ($index)"
}

shoot() {
    local app="$1" suffix="$2" source="$3" scene mode dark delay
    for scene in "${SCENES[@]}"; do
        [[ "$scene" =~ ^[[:alnum:]_-]+$ ]] || { echo "Invalid scene" >&2; return 1; }
        if ! grep -q "\"$scene\"" "$source/Sources/Glossa/AppDelegate.swift"; then
            if [[ -z "$suffix" ]]; then echo "Unknown scene $scene" >&2; return 1; fi
            echo "$scene was added after $BEFORE"
            continue
        fi
        export GLOSSA_DEBUG_SCENE="$scene"
        delay=1.6
        unset GLOSSA_DEBUG_ENGINE
        case "$scene" in settings|engines|input|inputResult|wideHover) export GLOSSA_DEBUG_ENGINE=apple;; chatGPTSlow|inputSlow) delay=2.0;; slow|imageSlow|pickSlow) delay=1.8;; pickSelected) delay=1.4;; pickCopied) delay=0.55;; captured) delay=1.1;; esac
        for mode in light dark; do
            dark=0; [[ $mode == dark ]] && dark=1
            capture "$app" "$scene-$mode$suffix" "$dark" "$delay"
        done
    done
}

swift build -j 4
scripts/preview-bundle.sh pack "$TMP/current/GlossaPreview.app" "$(swift build --show-bin-path)"
shoot "$TMP/current/GlossaPreview.app" "" "$ROOT"
if [[ -n $BEFORE ]]; then
    prepare_reference
    scripts/preview-bundle.sh pack "$TMP/reference/GlossaPreview.app" "$(cd "$TMP/reference" && swift build --show-bin-path)"
    shoot "$TMP/reference/GlossaPreview.app" "-before" "$TMP/reference"
fi
echo "Screenshots in build/screenshots"
