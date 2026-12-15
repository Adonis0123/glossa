#!/usr/bin/env bash
# Rebuild README images from isolated native windows and installed English / Chinese packs.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"
OUT="${1:-docs/images}"
raw_tmp="$(mktemp -d)" || exit 1
[[ -n "$raw_tmp" && -d "$raw_tmp" ]] || { echo "Failed to create temporary directory." >&2; exit 1; }
tmp="$(cd "$raw_tmp" && pwd -P)" || exit 1
[[ -n "$tmp" && "$tmp" != "/" && "$tmp" != "$ROOT" && "$tmp" != "$ROOT/"* ]] \
    || { echo "Refusing unsafe temporary directory: $tmp" >&2; exit 1; }
cleanup() {
    if [[ -n "${tmp:-}" && "$tmp" != "/" && "$tmp" != "$ROOT" && "$tmp" != "$ROOT/"* && -d "$tmp" ]]; then
        rm -rf "$tmp"
    fi
}
trap cleanup EXIT
app="$ROOT/build/.preview-cache.noindex/current/GlossaPreview.app"
swift build -j 4
bin="$(swift build --show-bin-path)"
unset GLOSSA_DEBUG_THEME GLOSSA_DEBUG_IMAGE GLOSSA_DEBUG_COMPACT GLOSSA_DEBUG_ENGINE GLOSSA_PREVIEW_LEASE
unset GLOSSA_DEBUG_SCENE GLOSSA_DEBUG_DARK GLOSSA_DEBUG_LANGUAGE GLOSSA_PREVIEW_BATCH
mkdir "$tmp/images"
tsv="$tmp/jobs.tsv"
: > "$tsv"
for language in en zh-CN; do
    debug_language="$language"
    if [[ "$language" == zh-CN ]]; then debug_language=zh-Hans; fi
    for scene in pickSelected ticket hover inputResult onboarding settings engines gemini; do
        dark=0
        case "$scene" in
            pickSelected) name=select ;;
            ticket) name=capture ;;
            inputResult) name=input ;;
            hover) name=hover; dark=1 ;;
            onboarding) name=setup ;;
            settings|engines|gemini) name="$scene" ;;
        esac
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$scene" "$name" "$language" "$debug_language" "$dark" "$tmp/$name-$language" >> "$tsv"
    done
done
python3 - "$tsv" "$tmp/batch.json" <<'PY'
import json, sys

tsv_path, json_path = sys.argv[1], sys.argv[2]
jobs = []
with open(tsv_path, encoding="utf-8") as handle:
    for raw in handle:
        raw = raw.rstrip("\n")
        if not raw:
            continue
        scene, _name, _lang, debug_language, dark, output = raw.split("\t")
        jobs.append({
            "scene": scene,
            "output": output,
            "dark": dark == "1",
            "times": [1.1],
            "language": debug_language,
            "realTranslation": True,
        })
with open(json_path, "w", encoding="utf-8") as handle:
    json.dump(jobs, handle, indent=2)
PY
GLOSSA_PREVIEW_BATCH="$tmp/batch.json" GLOSSA_PREVIEW_OUTPUT="$tmp/batch" \
    scripts/preview-bundle.sh run "$app" "$bin"
if ! grep -Eq '^Preview launch .*\.preview pid=[0-9]+ ppid=1$' "$tmp/batch.log"; then
    echo "Could not start an independent preview app for README images." >&2
    tail -20 "$tmp/batch.log" "$tmp/batch.err" >&2 || true
    exit 1
fi
while IFS=$'\t' read -r _scene name language _debug_language _dark prefix; do
    if [[ ! -s "$prefix-0-0.png" ]]; then
        echo "Could not render $name ($language). Check the installed English and Simplified Chinese packs." >&2
        tail -20 "$tmp/batch.log" "$tmp/batch.err" >&2 || true
        exit 1
    fi
    # Keep the panoramic photos small enough to load on the profile. UI-only shots stay lossless.
    if [[ "$name" == select || "$name" == capture ]]; then
        sips -s format jpeg -s formatOptions 94 "$prefix-0-0.png" \
            --out "$tmp/images/$name-$language.jpg" >/dev/null
    else
        mv "$prefix-0-0.png" "$tmp/images/$name-$language.png"
    fi
done < "$tsv"
# Keep the published set intact if any scene was unavailable.
mkdir -p "$OUT"
cp "$tmp/images/"*.{jpg,png} "$OUT/"
