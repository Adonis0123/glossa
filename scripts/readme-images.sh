#!/usr/bin/env bash
# Rebuild README images from isolated native windows and installed English / Chinese packs.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
app="$tmp/GlossaPreview.app"
swift build -j 4
scripts/preview-bundle.sh pack "$app" "$(swift build --show-bin-path)"
unset GLOSSA_DEBUG_THEME GLOSSA_DEBUG_IMAGE GLOSSA_DEBUG_COMPACT GLOSSA_DEBUG_ENGINE GLOSSA_PREVIEW_LEASE
export GLOSSA_DEBUG_REAL_TRANSLATION=1 GLOSSA_PREVIEW_TIMES=1.1
mkdir "$tmp/images"
for language in en zh-CN; do
    export GLOSSA_DEBUG_LANGUAGE="$language"
    if [[ "$language" == zh-CN ]]; then export GLOSSA_DEBUG_LANGUAGE=zh-Hans; fi
    for scene in pickSelected ticket hover inputResult onboarding settings engines; do
        export GLOSSA_DEBUG_SCENE="$scene" GLOSSA_DEBUG_DARK=0
        case "$scene" in
            pickSelected) name=select ;;
            ticket) name=capture ;;
            inputResult) name=input ;;
            hover) name=hover; export GLOSSA_DEBUG_DARK=1 ;;
            onboarding) name=setup ;;
            settings|engines) name="$scene" ;;
        esac
        prefix="$tmp/$name-$language"
        GLOSSA_PREVIEW_OUTPUT="$prefix" scripts/preview-bundle.sh open "$app"
        if [[ ! -s "$prefix-0-0.png" ]] || ! grep -Eq '^Preview launch .*\.preview pid=[0-9]+ ppid=1$' "$prefix.log"; then
            echo "Could not render $name ($language). Check the installed English and Simplified Chinese packs." >&2
            exit 1
        fi
        # Keep the panoramic photos small enough to load on the profile. UI-only shots stay lossless.
        if [[ "$name" == select || "$name" == capture ]]; then
            sips -s format jpeg -s formatOptions 94 "$prefix-0-0.png" \
                --out "$tmp/images/$name-$language.jpg" >/dev/null
        else
            mv "$prefix-0-0.png" "$tmp/images/$name-$language.png"
        fi
    done
done
# Keep the published set intact if any scene was unavailable.
mkdir -p docs/images
cp "$tmp/images/"*.{jpg,png} docs/images/
