#!/usr/bin/env bash
# Build the Finder drag installer and Sparkle archive without running Finder or Glossa.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
APP="$ROOT/build/app.noindex/Glossa.app"
[[ -d "$APP" && ! -L "$APP" ]] || { echo "Build Glossa.app with scripts/bundle.sh first." >&2; exit 1; }
codesign --verify --deep --strict "$APP"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || { echo "Invalid Glossa version." >&2; exit 1; }
DMG="build/Glossa-$VERSION.dmg"
ZIP="build/Glossa-$VERSION.zip"
[[ ! -L build && ! -L "$DMG" && ! -L "$ZIP" ]] || { echo "Refusing a linked output path." >&2; exit 1; }
PYTHON="${PYTHON:-python3}"
"$PYTHON" -c 'import sys; assert sys.version_info >= (3, 11)' || {
  echo "Packaging requires Python 3.11 or newer. Set PYTHON to its executable." >&2; exit 1;
}
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/glossa-dmg.XXXXXX")"
MOUNT="$STAGING/mounted"
mounted=0
cleanup() {
  if (( mounted )); then diskutil eject "$MOUNT" >/dev/null || return 1; fi
  rm -rf "$STAGING"
}
trap cleanup EXIT

echo "==> Preparing the installer layout"
"$PYTHON" -m venv "$STAGING/env"
"$STAGING/env/bin/python" -m pip --disable-pip-version-check install --no-input --quiet --require-hashes \
    --only-binary=:all: -r packaging/dmg/requirements.txt
swiftc -parse-as-library Sources/Glossa/Theme.swift packaging/dmg/{Background,InstallGuide}.swift -o "$STAGING/draw"
"$STAGING/draw" "$STAGING"
GUIDE="Help 安装帮助.pdf"
[[ -s "$STAGING/$GUIDE" ]] || { echo "Could not render the installation guide." >&2; exit 1; }

echo "==> Creating $DMG"
"$STAGING/env/bin/dmgbuild" -s packaging/dmg/settings.py -D "app=$APP" \
    -D "guide=$STAGING/$GUIDE" -D "icon=$ROOT/Resources/AppIcon.icns" \
    -D "background=$STAGING/background.png" Glossa "$STAGING/Glossa.dmg"
if [[ -n "${GLOSSA_SIGN_IDENTITY:-}" && "$GLOSSA_SIGN_IDENTITY" != "-" ]]; then
  sign=(codesign --force --sign "$GLOSSA_SIGN_IDENTITY")
  if [[ "$GLOSSA_SIGN_IDENTITY" == "Developer ID Application:"* ]]; then sign+=(--timestamp); fi
  "${sign[@]}" "$STAGING/Glossa.dmg"
  codesign --verify --strict "$STAGING/Glossa.dmg"
fi
hdiutil verify "$STAGING/Glossa.dmg" >/dev/null
# Finder attributes such as "hide extension" can break an otherwise valid signature.
mkdir "$MOUNT"
diskutil image attach --readOnly --mountOptions nobrowse --mountPoint "$MOUNT" "$STAGING/Glossa.dmg" >/dev/null
mounted=1
codesign --verify --deep --strict "$MOUNT/Glossa.app"
cmp "$APP/Contents/_CodeSignature/CodeResources" "$MOUNT/Glossa.app/Contents/_CodeSignature/CodeResources"
cmp "$APP/Contents/MacOS/Glossa" "$MOUNT/Glossa.app/Contents/MacOS/Glossa"
cmp "$STAGING/$GUIDE" "$MOUNT/$GUIDE"
[[ "$(readlink "$MOUNT/Applications")" == /Applications && -s "$MOUNT/.DS_Store" ]] \
    || { echo "Invalid Finder installer layout." >&2; exit 1; }
diskutil eject "$MOUNT" >/dev/null
mounted=0

echo "==> Creating $ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$STAGING/Glossa.zip"
unzip -tq "$STAGING/Glossa.zip" >/dev/null
# ZIP tools may drop framework symlinks or seal a modified resource.
ditto -x -k "$STAGING/Glossa.zip" "$STAGING/check.noindex"
codesign --verify --deep --strict "$STAGING/check.noindex/Glossa.app"
mv -f "$STAGING/Glossa.dmg" "$DMG"
mv -f "$STAGING/Glossa.zip" "$ZIP"
printf '%s\n%s\n' "$ROOT/$DMG" "$ROOT/$ZIP"
