#!/usr/bin/env bash
# Build an isolated fixture app or ask Launch Services to start it. Never execute a GUI binary here.
set -euo pipefail
cd "$(dirname "$0")/.."
operation="${1:?Expected pack or open}"
app="${2:?Missing preview app path}"
[[ "$app" == /*/GlossaPreview.app ]] || { echo "Use an absolute GlossaPreview.app path." >&2; exit 64; }
contents="$app/Contents"
plist="$contents/Info.plist"
identifier=io.github.adonis0123.glossa.preview
case "$operation" in
pack)
    bin="${3:?Missing SwiftPM directory}"
    [[ -x "$bin/Glossa" && ! -e "$app" && ! -L "$app" ]] || { echo "Missing build or destination already exists." >&2; exit 1; }
    mkdir -p "$contents"/{MacOS,Resources,Frameworks}
    cp Resources/Info.plist "$plist"
    plutil -replace CFBundleIdentifier -string "$identifier" "$plist"
    plutil -replace CFBundleExecutable -string GlossaPreview "$plist"
    plutil -replace CFBundleName -string GlossaPreview "$plist"
    plutil -replace CFBundleDisplayName -string 'Glossa Preview' "$plist"
    plutil -replace CFBundleShortVersionString -string '0.0.0' "$plist"
    plutil -replace CFBundleVersion -string '1' "$plist"
    for key in SUFeedURL SUPublicEDKey SURequireSignedFeed SUVerifyUpdateBeforeExtraction NSScreenCaptureUsageDescription; do
        plutil -remove "$key" "$plist"
    done
    plutil -lint "$plist" >/dev/null
    cp Resources/{AppIcon.icns,MenuBarIcon*.png,RockyRail.jpg} "$contents/Resources/"
    exe="$contents/MacOS/GlossaPreview"
    cp "$bin/Glossa" "$exe"
    framework="$bin/Sparkle.framework"
    [[ -d "$framework" ]] || framework="$bin/PackageFrameworks/Sparkle.framework"
    ditto "$framework" "$contents/Frameworks/Sparkle.framework"
    if ! otool -l "$exe" | grep -F 'path @executable_path/../Frameworks ' >/dev/null; then
        install_name_tool -add_rpath '@executable_path/../Frameworks' "$exe"
    fi
    # Independent identity, no updater, no live engines or device permissions.
    codesign --force --sign "${GLOSSA_SIGN_IDENTITY:-Glossa Self-Signed Code Signing}" "$app"
    codesign --verify --deep --strict "$app"
    ;;
open)
    [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == "$identifier" ]]
    codesign --verify --deep --strict "$app"
    scene="${GLOSSA_DEBUG_SCENE:?Select a preview scene}"
    [[ "$scene" =~ ^[[:alnum:]_-]+$ ]] || exit 64
    args=(-n -g -W --env GLOSSA_STUBS=1 --env "GLOSSA_DEBUG_SCENE=$scene")
    for key in GLOSSA_DEBUG_DARK GLOSSA_DEBUG_LANGUAGE GLOSSA_DEBUG_ENGINE GLOSSA_DEBUG_THEME GLOSSA_DEBUG_COMPACT \
               GLOSSA_DEBUG_IMAGE GLOSSA_DEBUG_REAL_OCR GLOSSA_DEBUG_REAL_TRANSLATION \
               GLOSSA_PREVIEW_OUTPUT GLOSSA_PREVIEW_TIMES GLOSSA_PREVIEW_LEASE; do
        [[ -z "${!key:-}" ]] || args+=(--env "$key=${!key}")
    done
    if [[ -n "${GLOSSA_PREVIEW_OUTPUT:-}" ]]; then
        args+=(--stdout "$GLOSSA_PREVIEW_OUTPUT.log" --stderr "$GLOSSA_PREVIEW_OUTPUT.err")
    fi
    exec /usr/bin/open "${args[@]}" "$app" --args -didShowOnboarding YES
    ;;
*) echo "Expected pack or open." >&2; exit 64 ;;
esac
