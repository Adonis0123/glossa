#!/usr/bin/env bash
# Usage: scripts/screenshots.sh [--before <git-ref>] [scene ...]
# Set GLOSSA_DEBUG_LANGUAGE to en or zh-Hans, or GLOSSA_DEBUG_THEME to blue, green or neutral, for one variant.
# Chinese and themed pictures go to build/screenshots/themes/<variant>-<scene>-<mode>-<n>.png, so they never replace the default set.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT"
BEFORE=""
if [[ "${1:-}" == "--before" ]]; then BEFORE="${2:?Missing ref}"; shift 2; fi
if [[ $# -gt 0 ]]; then
    SCENES=("$@")
else
    SCENES=(hover wideHover selectionFloat input inputResult inputNarrow inputRetained inputSlow inputError inputPaste inputPasteFailed writing written writeKept writeBack writeHint edit long slow term chatGPTSlow chatGPTError fallback languagePack noText emptyCapture
            region regionSelection captured image imageText imageEdit imageSingle imageSlow imageEmpty imageError
            regionText regionWord regionCopied regionPicked regionTextSelection ticket pick pickSelected pickText pickEdit pickCopied pickEmpty pickError pickSlow
            snipHover snipDetect snipLoupe snipSelection snipArmed snipNotes annotate annotateText annotateRedact annotateSpotlight annotateMeasure annotateNotes annotateNoteTyping
            pin pinText pinColor pinThumbnail pinClickThrough pinReading pinError pinEmpty
            clips clipsReading clipsReadingError clipsNarrow clipsWide clipsSearch clipsSearchDeep clipsCategory clipsPrivate clipsPrivateShown clipsActions clipsSelection clipsPreview clipsPreviewZoomed clipsVideo clipsSave clipsBlanks clipsAI clipsAIError clipsTranslate
            clipsOff clipsEmpty clipsNoMatch clipsPaused clipsDenied clipsDeleted clipsQueue library libraryReading libraryEmpty libraryEdit libraryAI libraryAIAnswer libraryCategory libraryPrivate
            clipImport clipImportError clipExport clipExportPlain clipboard clipboardOff clipboardEnd
            settings shortcuts shortcutsConflict shortcutsConflictEnd shortcutsEnd noShortcuts screenshots screenshotsEnd engines chatGPT apiKey claudeCode googleCloud gemini trialSlow trialError trialResult command speech
            privacy updates updateIdle updateDownload updateReady onboarding onboardingReady onboardingDisk onboardingRelocated
            accessibilityGuide accessibilityPicker screenGuide)
fi

deduped_scenes=()
for scene in "${SCENES[@]}"; do
    seen=0
    for existing in "${deduped_scenes[@]+"${deduped_scenes[@]}"}"; do
        if [[ "$existing" == "$scene" ]]; then seen=1; break; fi
    done
    if [[ "$seen" -eq 0 ]]; then deduped_scenes+=("$scene"); fi
done
SCENES=("${deduped_scenes[@]}")

OUT="$ROOT/build/screenshots"
VARIANT=""
case "${GLOSSA_DEBUG_LANGUAGE:-en}" in
    en) ;;
    zh*) VARIANT="zh-" ;;
    *) echo "Unknown GLOSSA_DEBUG_LANGUAGE: use en or zh-Hans" >&2; exit 1 ;;
esac
case "${GLOSSA_DEBUG_THEME:-amber}" in
    amber) ;;
    blue|green|neutral) VARIANT="$VARIANT$GLOSSA_DEBUG_THEME-" ;;
    *) echo "Unknown GLOSSA_DEBUG_THEME: use amber, blue, green or neutral" >&2; exit 1 ;;
esac
if [[ -n "$VARIANT" ]]; then OUT="$OUT/themes"; fi
CACHE_APP="$ROOT/build/.preview-cache.noindex/current/GlossaPreview.app"
raw_tmp="$(mktemp -d)" || exit 1
[[ -n "$raw_tmp" && -d "$raw_tmp" ]] || { echo "Failed to create temporary directory." >&2; exit 1; }
TMP="$(cd "$raw_tmp" && pwd -P)" || exit 1
[[ -n "$TMP" && "$TMP" != "/" && "$TMP" != "$ROOT" && "$TMP" != "$ROOT/"* ]] \
    || { echo "Refusing unsafe temporary directory: $TMP" >&2; exit 1; }
REF_APP=""
cleanup() {
    local status=$?
    local keep_tmp=0
    if [[ -n "${REF_APP:-}" && -e "$REF_APP" ]]; then
        if ! scripts/preview-bundle.sh unregister "$REF_APP"; then
            echo "Warning: failed to unregister temporary preview app; keeping it at: $REF_APP" >&2
            echo "Run manually once fixed: scripts/preview-bundle.sh unregister \"$REF_APP\" && rm -rf \"$TMP\"" >&2
            keep_tmp=1
            if [[ "$status" -eq 0 ]]; then status=1; fi
        fi
    fi
    if [[ "$keep_tmp" -eq 0 && -n "${TMP:-}" && "$TMP" != "/" && "$TMP" != "$ROOT" && "$TMP" != "$ROOT/"* && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
    exit "$status"
}
trap cleanup EXIT
mkdir -p "$OUT"
unset GLOSSA_DEBUG_IMAGE GLOSSA_DEBUG_REAL_OCR GLOSSA_DEBUG_REAL_TRANSLATION GLOSSA_DEBUG_COMPACT
unset GLOSSA_PREVIEW_LEASE GLOSSA_DEBUG_ENGINE GLOSSA_PREVIEW_BATCH
# WHY: Older revisions may lack the debug renderer. Instrument only the temporary archive.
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

supports_batch() {
    local source="$1"
    [[ -f "$source/Sources/Glossa/PreviewSnapshots.swift" ]] \
        && grep -q 'GLOSSA_PREVIEW_BATCH' "$source/Sources/Glossa/PreviewSnapshots.swift" \
        && grep -q 'PreviewBatchRunner' "$source/Sources/Glossa/AppDelegate.swift"
}

scene_params() {
    local scene="$1"
    SCENE_DELAY=1.6
    SCENE_ENGINE=""
    case "$scene" in
        settings|engines|chatGPT|apiKey|claudeCode|gemini|googleCloud|trial*|command|input|inputPaste|inputPasteFailed|inputResult|inputNarrow|wideHover) SCENE_ENGINE=apple ;;
        chatGPTSlow|inputSlow) SCENE_DELAY=2.0 ;;
        slow|imageSlow|pickSlow) SCENE_DELAY=1.8 ;;
        pickSelected) SCENE_DELAY=1.4 ;;
        pickCopied) SCENE_DELAY=0.55 ;;
        captured) SCENE_DELAY=1.1 ;;
    esac
}

collect_tag() {
    local tag="$1" log_file="$2" err_file="$3"
    local prefix="$TMP/$tag" file index=0
    for file in "$prefix"-0-*.png; do
        [[ -f $file ]] || continue
        mv "$file" "$OUT/$VARIANT$tag-$index.png"
        index=$((index + 1))
    done
    if [[ "$index" == 0 ]]; then
        echo "No window for $tag" >&2
        tail -20 "$log_file" "$err_file" >&2 || true
        return 1
    fi
    echo "$tag ($index)"
}

capture_single() {
    local app="$1" bin="$2" tag="$3" dark="$4" delay="$5"
    local prefix="$TMP/$tag"
    GLOSSA_PREVIEW_OUTPUT="$prefix" GLOSSA_PREVIEW_TIMES="$delay" GLOSSA_DEBUG_DARK="$dark" \
        scripts/preview-bundle.sh run "$app" "$bin"
    if ! grep -Eq '^Preview launch .*\.preview pid=[0-9]+ ppid=1$' "$prefix.log"; then
        echo "No independent preview launch for $tag" >&2
        exit 1
    fi
    collect_tag "$tag" "$prefix.log" "$prefix.err"
}

shoot_single() {
    local app="$1" bin="$2" suffix="$3" source="$4" scene mode dark
    for scene in "${SCENES[@]}"; do
        [[ "$scene" =~ ^[[:alnum:]_-]+$ ]] || { echo "Invalid scene" >&2; return 1; }
        if ! grep -q "\"$scene\"" "$source/Sources/Glossa/AppDelegate.swift"; then
            if [[ -z "$suffix" ]]; then echo "Unknown scene $scene" >&2; return 1; fi
            echo "$scene was added after $BEFORE"
            continue
        fi
        export GLOSSA_DEBUG_SCENE="$scene"
        scene_params "$scene"
        if [[ -n "$SCENE_ENGINE" ]]; then export GLOSSA_DEBUG_ENGINE="$SCENE_ENGINE"; else unset GLOSSA_DEBUG_ENGINE; fi
        for mode in light dark; do
            dark=0; [[ $mode == dark ]] && dark=1
            capture_single "$app" "$bin" "$scene-$mode$suffix" "$dark" "$SCENE_DELAY"
        done
    done
}

shoot_batch() {
    local app="$1" bin="$2" suffix="$3" source="$4" scene mode dark tag
    local tsv="$TMP/batch$suffix.tsv"
    local batch_prefix="$TMP/batch$suffix"
    local tags=()
    : > "$tsv"
    for scene in "${SCENES[@]}"; do
        [[ "$scene" =~ ^[[:alnum:]_-]+$ ]] || { echo "Invalid scene" >&2; return 1; }
        if ! grep -q "\"$scene\"" "$source/Sources/Glossa/AppDelegate.swift"; then
            if [[ -z "$suffix" ]]; then echo "Unknown scene $scene" >&2; return 1; fi
            echo "$scene was added after $BEFORE"
            continue
        fi
        scene_params "$scene"
        for mode in light dark; do
            dark=0; [[ $mode == dark ]] && dark=1
            tag="$scene-$mode$suffix"
            tags+=("$tag")
            printf '%s\t%s\t%s\t%s\t%s\n' "$scene" "$TMP/$tag" "$dark" "$SCENE_DELAY" "$SCENE_ENGINE" >> "$tsv"
        done
    done
    if [[ ${#tags[@]} -eq 0 ]]; then
        return 0
    fi
    python3 - "$tsv" "$batch_prefix.json" <<'PY'
import json, sys

tsv_path, json_path = sys.argv[1], sys.argv[2]
jobs = []
with open(tsv_path, encoding="utf-8") as handle:
    for raw in handle:
        raw = raw.rstrip("\n")
        if not raw:
            continue
        scene, output, dark, delay, engine = raw.split("\t")
        job = {
            "scene": scene,
            "output": output,
            "dark": dark == "1",
            "times": [float(delay)],
        }
        if engine:
            job["engine"] = engine
        jobs.append(job)
with open(json_path, "w", encoding="utf-8") as handle:
    json.dump(jobs, handle, indent=2)
PY
    unset GLOSSA_DEBUG_SCENE GLOSSA_DEBUG_DARK GLOSSA_DEBUG_ENGINE GLOSSA_PREVIEW_TIMES
    GLOSSA_PREVIEW_BATCH="$batch_prefix.json" GLOSSA_PREVIEW_OUTPUT="$batch_prefix" \
        scripts/preview-bundle.sh run "$app" "$bin"
    if ! grep -Eq '^Preview launch .*\.preview pid=[0-9]+ ppid=1$' "$batch_prefix.log"; then
        echo "No independent preview launch for batch$suffix" >&2
        tail -20 "$batch_prefix.log" "$batch_prefix.err" >&2 || true
        exit 1
    fi
    for tag in "${tags[@]}"; do
        collect_tag "$tag" "$batch_prefix.log" "$batch_prefix.err"
    done
}

shoot() {
    local app="$1" bin="$2" suffix="$3" source="$4"
    if supports_batch "$source"; then
        shoot_batch "$app" "$bin" "$suffix" "$source"
    else
        shoot_single "$app" "$bin" "$suffix" "$source"
    fi
}

swift build -j 4
CURRENT_BIN="$(swift build --show-bin-path)"
shoot "$CACHE_APP" "$CURRENT_BIN" "" "$ROOT"
if [[ -n $BEFORE ]]; then
    prepare_reference
    REF_APP="$TMP/reference/GlossaPreview.app"
    REF_BIN="$(cd "$TMP/reference" && swift build --show-bin-path)"
    shoot "$REF_APP" "$REF_BIN" "-before" "$TMP/reference"
fi
echo "Screenshots in ${OUT#"$ROOT/"}"
