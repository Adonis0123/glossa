#!/usr/bin/env bash
# WHY: Command-line arguments would expose the private signing key to process listings.
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
REPO="${GLOSSA_RELEASE_REPOSITORY:?Set GLOSSA_RELEASE_REPOSITORY to the release owner/repository}"
[[ "$REPO" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || die "Invalid repository"
PLIST="build/app.noindex/Glossa.app/Contents/Info.plist"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$PLIST")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Use a three-part release version"
BIN=.build/artifacts/sparkle/Sparkle/bin
ZIP="Glossa-$VERSION.zip"
out=build
unset signing_key
if [[ $# -ge 2 && "$1" == --account && -n "$2" ]]; then
    signing=(--account "$2")
    shift 2
elif [[ $# == 0 || "$1" == --stage ]]; then
    IFS= read -r signing_key || [[ -n "${signing_key:-}" ]] || die "Supply the signing key on stdin"
    signing=(--ed-key-file -)
else
    die "usage: scripts/make-appcast.sh [--account name] [--stage directory-name]"
fi
if [[ $# == 2 && "$1" == --stage && "$2" =~ ^\.release-[a-zA-Z0-9_-]+$ ]]; then
    out="build/$2"
elif [[ $# != 0 ]]; then
    die "Invalid staging directory"
fi
[[ -d "$out" && ! -L "$out" && ! -L build && ! -L "$out/appcast.xml" && ! -d "$out/appcast.xml" ]] || die "Invalid feed destination"
[[ -f "$out/$ZIP" && ! -L "$out/$ZIP" && -x "$BIN/generate_appcast" ]] || die "Missing the release ZIP or Sparkle tools"
sign() {
    if [[ -n "${signing_key:-}" ]]; then
        printf '%s' "$signing_key" | "$@"
    else
        "$@"
    fi
}
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/glossa-feed.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
cp "$out/$ZIP" "$STAGE/$ZIP"
codesign --verify --deep --strict build/app.noindex/Glossa.app
for item in Info.plist MacOS/Glossa _CodeSignature/CodeResources; do
    unzip -p "$STAGE/$ZIP" "Glossa.app/Contents/$item" | cmp -s - "build/app.noindex/Glossa.app/Contents/$item" \
        || die "The ZIP does not contain the current signed build. Run scripts/make-dmg.sh again."
done
options=(--maximum-deltas 0)
previous=""
if [[ "$out" != build && -d "$out/base" ]]; then
    build="$(plutil -extract CFBundleVersion raw "$PLIST")"
    previous="$(plutil -extract CFBundleVersion raw "$out/base/Info.plist")"
    version="$(plutil -extract CFBundleShortVersionString raw "$out/base/Info.plist")"
    [[ "$previous" =~ ^[0-9]+$ && "$build" =~ ^[0-9]+$ && "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid delta versions"
    sign "$BIN/sign_update" --verify "${signing[@]}" "$out/base/appcast.xml"
    cp "$out/base/Glossa-$version.zip" "$STAGE/"
    options=(--versions "$build" --maximum-deltas 1)
fi
sign "$BIN/generate_appcast" "${signing[@]}" "${options[@]}" \
    --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/" \
    --link "https://github.com/$REPO" -o "$STAGE/appcast.xml" "$STAGE"
sign "$BIN/sign_update" --verify "${signing[@]}" "$STAGE/appcast.xml"
unset signing_key
swift scripts/verify-update.swift "$PLIST" "$STAGE/appcast.xml" "$out/$ZIP" "$REPO" ${previous:+"$previous"}
if [[ -n "$previous" ]]; then
    patch="Glossa$build-$previous.delta"
    if [[ -f "$STAGE/$patch" ]]; then
        ditto -x -k "$out/base/Glossa-$version.zip" "$STAGE/source"
        "$BIN/BinaryDelta" apply "$STAGE/source/Glossa.app" "$STAGE/Glossa.app" "$STAGE/$patch"
        codesign --verify --deep --strict "$STAGE/Glossa.app"
        for item in Info.plist MacOS/Glossa _CodeSignature/CodeResources; do
            cmp -s "$STAGE/Glossa.app/Contents/$item" "build/app.noindex/Glossa.app/Contents/$item" \
                || die "The patch does not reconstruct the signed release."
        done
        mv "$STAGE/$patch" "$out/$patch"
    fi
fi
mv -f "$STAGE/appcast.xml" "$out/appcast.xml"
