#!/usr/bin/env bash
# The appcast and its single full archive are uploaded as assets of the same release.
# Sign with a named local Sparkle account, or use a base64 key from stdin in CI.
# Never pass private key material as a command-line argument.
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
[[ -f "build/$ZIP" && -x "$BIN/generate_appcast" ]] || die "Run bundle.sh and make-dmg.sh first"
output=build/appcast.xml
if [[ $# == 4 && "$1" == --account && "$3" == --stage ]]; then
    [[ "$4" =~ ^\.release-[a-zA-Z0-9_-]+$ && -d "build/$4" && ! -L "build/$4" ]] || die "Invalid staging directory"
    output="build/$4/appcast.xml"
    set -- "$1" "$2"
fi
[[ ! -L build && ! -L "$output" && ! -d "$output" ]] || die "Invalid feed destination"
unset signing_key
if [[ $# == 2 && "$1" == --account && -n "$2" ]]; then
    signing=(--account "$2")
elif [[ $# == 0 ]]; then
    IFS= read -r signing_key || [[ -n "${signing_key:-}" ]] || die "Supply the signing key on stdin"
    signing=(--ed-key-file -)
else
    die "usage: scripts/make-appcast.sh [--account name [--stage directory-name]]"
fi
sign() {
    if [[ -n "${signing_key:-}" ]]; then
        printf '%s' "$signing_key" | "$@"
    else
        "$@"
    fi
}
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/glossa-feed.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
cp "build/$ZIP" "$STAGE/$ZIP"
codesign --verify --deep --strict build/app.noindex/Glossa.app
for item in Info.plist MacOS/Glossa _CodeSignature/CodeResources; do
    unzip -p "$STAGE/$ZIP" "Glossa.app/Contents/$item" | cmp -s - "build/app.noindex/Glossa.app/Contents/$item" \
        || die "The ZIP does not contain the current signed build. Run scripts/make-dmg.sh again."
done
sign "$BIN/generate_appcast" "${signing[@]}" --maximum-deltas 0 \
    --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/" \
    --link "https://github.com/$REPO" -o "$STAGE/appcast.xml" "$STAGE"
sign "$BIN/sign_update" --verify "${signing[@]}" "$STAGE/appcast.xml"
unset signing_key
swift scripts/verify-update.swift "$PLIST" "$STAGE/appcast.xml" "build/$ZIP" "$REPO"
mv -f "$STAGE/appcast.xml" "$output"
