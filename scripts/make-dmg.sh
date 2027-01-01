#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
APP="$ROOT/build/app.noindex/Glossa.app"
[[ -d "$APP" && ! -L "$APP" ]] || { echo "Build Glossa.app with scripts/bundle.sh first." >&2; exit 1; }
codesign --verify --deep --strict "$APP"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || { echo "Invalid Keyling version." >&2; exit 1; }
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
# WHY: Reinstalling pinned wheels and recompiling the artwork cost more than the rest of this script.
CACHE="$ROOT/build/cache.noindex"
key() { shasum -a 256 | cut -c 1-16; }
mkdir -p "$CACHE"
ENV="$CACHE/dmgbuild-$({ "$PYTHON" -c 'import sys; print(sys.version, sys.base_prefix)'; cat packaging/dmg/requirements.txt; } | key)"
if [[ ! -e "$ENV/ready" ]] || ! "$ENV/bin/python" -c 'import dmgbuild' 2>/dev/null; then
  rm -rf "$ENV"
  # WHY: A virtual environment records its own path, so build it in place and mark it when complete.
  "$PYTHON" -m venv "$ENV"
  "$ENV/bin/python" -m pip --disable-pip-version-check install --no-input --quiet --require-hashes \
      --only-binary=:all: -r packaging/dmg/requirements.txt
  touch "$ENV/ready"
fi
ARTWORK=(Sources/Glossa/Theme.swift packaging/dmg/{Background,InstallGuide}.swift)
DRAW="$CACHE/draw-$({ swiftc --version 2>&1; cat "${ARTWORK[@]}"; } | key)"
if [[ ! -x "$DRAW" ]]; then
  swiftc -parse-as-library "${ARTWORK[@]}" -o "$STAGING/draw"
  mv -f "$STAGING/draw" "$DRAW"
fi
"$DRAW" "$STAGING"
GUIDE="Help 安装帮助.pdf"
[[ -s "$STAGING/$GUIDE" ]] || { echo "Could not render the installation guide." >&2; exit 1; }

echo "==> Creating $DMG"
"$ENV/bin/dmgbuild" -s packaging/dmg/settings.py -D "app=$APP" \
    -D "guide=$STAGING/$GUIDE" -D "icon=$ROOT/Resources/AppIcon.icns" \
    -D "background=$STAGING/background.png" Keyling "$STAGING/Glossa.dmg"
# WHY: Only Developer ID disk images should be signed; a self-signed DMG adds a second Gatekeeper prompt on open.
if [[ "${GLOSSA_SIGN_IDENTITY:-}" == "Developer ID Application:"* ]]; then
  codesign --force --sign "$GLOSSA_SIGN_IDENTITY" --timestamp "$STAGING/Glossa.dmg"
  codesign --verify --strict "$STAGING/Glossa.dmg"
elif [[ "${GLOSSA_NOTARIZE:-}" == "1" ]]; then
  echo "Developer ID Application signing identity is required when GLOSSA_NOTARIZE=1." >&2
  exit 1
fi
hdiutil verify "$STAGING/Glossa.dmg" >/dev/null
# WHY: Finder attributes such as “hide extension” can invalidate a signature.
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
# WHY: ZIP tools can drop framework symlinks or modify sealed resources.
ditto -x -k "$STAGING/Glossa.zip" "$STAGING/check.noindex"
codesign --verify --deep --strict "$STAGING/check.noindex/Glossa.app"
mv -f "$STAGING/Glossa.dmg" "$DMG"
mv -f "$STAGING/Glossa.zip" "$ZIP"
printf '%s\n%s\n' "$ROOT/$DMG" "$ROOT/$ZIP"
