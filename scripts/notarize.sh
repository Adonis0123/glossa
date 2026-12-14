#!/usr/bin/env bash
# For release builds signed with Developer ID. Authentication stays in a temporary directory.
set -euo pipefail
umask 077
item="${1:?Pass the signed application or disk image}"
[[ -e "$item" && ! -L "$item" ]] || { echo "Missing signed item." >&2; exit 1; }
codesign --verify --deep --strict "$item"
identity="$(codesign -dvv "$item" 2>&1)"
grep -q '^Authority=Developer ID Application:' <<< "$identity" \
    || { echo "Apple notarization requires Developer ID Application signing." >&2; exit 1; }
: "${NOTARY_KEY_BASE64:?Missing team API key}" "${NOTARY_KEY_ID:?Missing key ID}" "${NOTARY_ISSUER:?Missing team issuer}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
printf '%s' "$NOTARY_KEY_BASE64" | base64 -D > "$tmp/AuthKey.p8"
unset NOTARY_KEY_BASE64
case "$item" in
  *.app) payload="$tmp/Glossa.zip"; ditto -c -k --keepParent "$item" "$payload" ;;
  *.dmg) payload="$item" ;;
  *) echo "Expected .app or .dmg" >&2; exit 64 ;;
esac
xcrun notarytool submit "$payload" --wait --timeout 15m --output-format json \
    --key "$tmp/AuthKey.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" > "$tmp/result.json"
[[ "$(plutil -extract status raw "$tmp/result.json")" == Accepted ]] \
    || { echo "Apple did not accept this build. Review the submission in App Store Connect." >&2; exit 1; }
xcrun stapler staple "$item"
xcrun stapler validate "$item"
