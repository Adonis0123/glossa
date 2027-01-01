#!/usr/bin/env bash
# WHY: Give ad-hoc builds a separate identity to protect the installed app’s permission grants.
# See docs/release.md for signing and update configuration.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Glossa"
DISPLAY_NAME="Keyling"
HELPER_NAME="GlossaBrowserHost"
# WHY: Spotlight skips .noindex directories, keeping the staged app out of search results.
APP="build/app.noindex/$APP_NAME.app"
CONTENTS="$APP/Contents"
DEFAULT_IDENTITY="Glossa Self-Signed Code Signing"
SIGN_IDENTITY="${GLOSSA_SIGN_IDENTITY:-$DEFAULT_IDENTITY}"

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# WHY: The -v filter hides local self-signed identities.
if [[ "$SIGN_IDENTITY" != "-" ]] && ! security find-identity -p codesigning 2>/dev/null | grep -qiF -- "$SIGN_IDENTITY"; then
  die "Code signing identity unavailable. Set GLOSSA_SIGN_IDENTITY to an existing code-signing certificate,
       or follow Local development in docs/release.md to create and import one. No app was replaced."
fi

if [[ -n "${GLOSSA_VERSION:-}" ]]; then
  VERSION="${GLOSSA_VERSION#v}"
else
  VERSION="$(git describe --tags --abbrev=0 --match 'v[0-9]*' --exclude '*-*' 2>/dev/null || true)"
  VERSION="${VERSION#v}"
  VERSION="${VERSION:-0.0.0}"
fi
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] \
  || die "version '$VERSION' must look like 1.2.3 (set GLOSSA_VERSION or tag vX.Y.Z)"
# WHY: Sparkle compares build numbers. Public build numbers must follow development build 66.
revision="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
BUILD="${GLOSSA_BUILD:-$((66 + revision))}"
[[ "$BUILD" =~ ^[0-9]+$ ]] || die "build number '$BUILD' must be an integer"
log "Version $VERSION ($BUILD)"

if [[ -n "${GLOSSA_SPARKLE_PUBLIC_KEY:-}" ]]; then
  [[ "$SIGN_IDENTITY" != "-" ]] || die "ad-hoc builds cannot subscribe to updates"
  [[ "${GLOSSA_RELEASE_REPOSITORY:-}" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] \
    || die "set GLOSSA_RELEASE_REPOSITORY to the GitHub owner/repository for this build"
  [[ "$GLOSSA_SPARKLE_PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] \
    && [[ "$(printf '%s' "$GLOSSA_SPARKLE_PUBLIC_KEY" | base64 -D | base64)" == "$GLOSSA_SPARKLE_PUBLIC_KEY" ]] \
    && [[ "$GLOSSA_SPARKLE_PUBLIC_KEY" != "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" ]] \
    || die "expected a 32-byte base64 Sparkle public key"
fi

read -r -a ARCHS <<< "${GLOSSA_ARCHS:-arm64 x86_64}"
arch_flags() { local a; for a in "$@"; do printf -- '--arch\n%s\n' "$a"; done; }

build() {
  local flags=()
  local line
  while IFS= read -r line; do flags+=("$line"); done < <(arch_flags "$@")
  # WHY: Packages that still support old systems pull in Swift's library for those systems, and the Command Line Tools have no Intel version of it.
  # Glossa needs macOS 26, which has all of that built in.
  flags+=(-Xswiftc -runtime-compatibility-version -Xswiftc none)
  swift build -j 4 -c release "${flags[@]}" >&2 || return 1
  swift build -c release "${flags[@]}" --show-bin-path
}

log "swift build -c release (${ARCHS[*]})"
if ! BIN_DIR="$(build "${ARCHS[@]}")"; then
  if (( ${#ARCHS[@]} > 1 )); then
    HOST_ARCH="$(uname -m)"
    printf 'note: the %s build failed. Falling back to %s only.\n' "${ARCHS[*]}" "$HOST_ARCH" >&2
    ARCHS=("$HOST_ARCH")
    BIN_DIR="$(build "${ARCHS[@]}")" || die "swift build failed"
  else
    die "swift build failed"
  fi
fi
[[ -x "$BIN_DIR/$APP_NAME" ]] || die "no executable at $BIN_DIR/$APP_NAME"
[[ -x "$BIN_DIR/$HELPER_NAME" ]] || die "no executable at $BIN_DIR/$HELPER_NAME"

# WHY: Sparkle’s license file also covers its embedded libraries.
NOTICE=.build/artifacts/sparkle/Sparkle/LICENSE
GRDB_NOTICE=.build/checkouts/GRDB.swift/LICENSE
SQLCIPHER_NOTICE=.build/checkouts/SQLCipher.swift/LICENSE.md
ZIP_NOTICE=.build/checkouts/ZIPFoundation/LICENSE
[[ -s LICENSE && -s THIRD_PARTY_NOTICES.md && -s "$NOTICE" && -s "$GRDB_NOTICE" && -s "$SQLCIPHER_NOTICE" && -s "$ZIP_NOTICE" ]] || die "Missing Keyling or third-party notices. Resolve the package and rebuild."

log "Assembling $APP"
[[ ! -L build && ! -L build/app.noindex && ! -L "$APP" ]] || die "refusing a linked build destination"
if [[ -e "$APP" ]]; then
  [[ -d "$APP" && -x /usr/bin/trash ]] || die "move the previous build out of $APP first"
  /usr/bin/trash "$APP"
fi
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$CONTENTS/Frameworks"
cp "$BIN_DIR/$APP_NAME" "$CONTENTS/MacOS/$APP_NAME"
cp "$BIN_DIR/$HELPER_NAME" "$CONTENTS/MacOS/$HELPER_NAME"
mkdir -p "$CONTENTS/Resources/Licenses"
cp LICENSE "$CONTENTS/Resources/Licenses/Glossa.txt"
cp THIRD_PARTY_NOTICES.md "$CONTENTS/Resources/Licenses/ThirdParty.txt"
cp "$NOTICE" "$CONTENTS/Resources/Licenses/Sparkle.txt"
cp "$GRDB_NOTICE" "$CONTENTS/Resources/Licenses/GRDB.txt"
cp "$SQLCIPHER_NOTICE" "$CONTENTS/Resources/Licenses/SQLCipher.txt"
cp "$ZIP_NOTICE" "$CONTENTS/Resources/Licenses/ZIPFoundation.txt"

PLIST="$CONTENTS/Info.plist"
cp Resources/Info.plist "$PLIST"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$PLIST"
plutil -replace CFBundleVersion -string "$BUILD" "$PLIST"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$PLIST")"
  plutil -replace CFBundleIdentifier -string "$BUNDLE_ID.adhoc" "$PLIST"
  plutil -replace CFBundleName -string "$DISPLAY_NAME (ad-hoc)" "$PLIST"
  plutil -replace CFBundleDisplayName -string "$DISPLAY_NAME (ad-hoc)" "$PLIST"
else
  # WHY: Only the signed Glossa app should appear in Finder's Open With menu, never previews or ad-hoc builds.
  plutil -insert CFBundleDocumentTypes -json '[
    { "CFBundleTypeName": "Image", "CFBundleTypeRole": "Viewer",
      "LSHandlerRank": "Alternate", "LSItemContentTypes": ["public.image"] }
  ]' "$PLIST"
  plutil -insert CFBundleURLTypes -json '[
    { "CFBundleURLName": "Glossa Window", "CFBundleTypeRole": "Viewer", "CFBundleURLSchemes": ["glossa"] }
  ]' "$PLIST"
fi
if [[ -n "${GLOSSA_SPARKLE_PUBLIC_KEY:-}" ]]; then
  plutil -replace SUPublicEDKey -string "$GLOSSA_SPARKLE_PUBLIC_KEY" "$PLIST"
  plutil -replace SUFeedURL -string "https://github.com/$GLOSSA_RELEASE_REPOSITORY/releases/latest/download/appcast.xml" "$PLIST"
else
  printf 'note: GLOSSA_SPARKLE_PUBLIC_KEY is not set. This build cannot verify or install updates.\n' >&2
  plutil -remove SUPublicEDKey "$PLIST"
  plutil -remove SUFeedURL "$PLIST"
fi
plutil -lint "$PLIST" >/dev/null
printf 'APPL????' > "$CONTENTS/PkgInfo"

find Resources -mindepth 1 -maxdepth 1 ! -name Info.plist ! -name '.*' -exec cp -R {} "$CONTENTS/Resources/" \;
# WHY: The localized name would hide the ad-hoc label.
if [[ "$SIGN_IDENTITY" == "-" ]]; then rm -r "$CONTENTS/Resources/en.lproj"; fi

# WHY: Extra bundles at the app root break code signing. Look them up via Bundle.main.resourceURL.
find "$BIN_DIR" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$CONTENTS/Resources/" \;

for dir in "$BIN_DIR" "$BIN_DIR/PackageFrameworks"; do
  [[ -d "$dir" ]] || continue
  while IFS= read -r fw; do
    ditto "$fw" "$CONTENTS/Frameworks/$(basename "$fw")"
  done < <(find "$dir" -maxdepth 1 -name '*.framework')
done
if [[ -z "$(ls -A "$CONTENTS/Frameworks")" ]]; then
  rmdir "$CONTENTS/Frameworks"
fi

# WHY: The installed app cannot depend on toolchain paths from the build machine.
EXE="$CONTENTS/MacOS/$APP_NAME"
HELPER_EXE="$CONTENTS/MacOS/$HELPER_NAME"
for bin in "$EXE" "$HELPER_EXE"; do
  RPATHS="$(otool -l "$bin" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }' | sort -u)"
  while IFS= read -r rpath; do
    case "$rpath" in
      /Library/Developer/*|/Applications/Xcode*) install_name_tool -delete_rpath "$rpath" "$bin" 2>/dev/null || true ;;
    esac
  done <<< "$RPATHS"
  if [[ "$bin" == "$EXE" ]] && ! grep -qx '@executable_path/../Frameworks' <<< "$RPATHS"; then
    install_name_tool -add_rpath '@executable_path/../Frameworks' "$EXE"
  fi
done

# WHY: Release debug symbols contain local paths. Strip only the staged copy.
xcrun strip -S "$EXE"
xcrun strip -S "$HELPER_EXE"
for bin in "$EXE" "$HELPER_EXE"; do
  if LC_ALL=C grep -aF -- "$ROOT/" "$bin" >/dev/null; then
    die "The staged executable $(basename "$bin") still contains source paths."
  fi
done

# WHY: Signing inside out preserves per-component flags that --deep would apply indiscriminately.
SIGN=(codesign --force --sign "$SIGN_IDENTITY" --options runtime)
if [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]]; then SIGN+=(--timestamp); fi
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  log "Signing ad-hoc as $BUNDLE_ID.adhoc, a separate app from Keyling"
else
  log "Signing the app and its embedded frameworks"
fi

SPARKLE="$CONTENTS/Frameworks/Sparkle.framework"
if [[ -d "$SPARKLE" ]]; then
  # Order and flags from https://sparkle-project.org/documentation/sandboxing/
  "${SIGN[@]}" "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
  "${SIGN[@]}" --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
  "${SIGN[@]}" "$SPARKLE/Versions/B/Autoupdate"
  "${SIGN[@]}" "$SPARKLE/Versions/B/Updater.app"
  "${SIGN[@]}" "$SPARKLE"
fi
if [[ -d "$CONTENTS/Frameworks" ]]; then
  while IFS= read -r fw; do
    [[ "$fw" == "$SPARKLE" ]] && continue
    "${SIGN[@]}" "$fw"
  done < <(find "$CONTENTS/Frameworks" -mindepth 1 -maxdepth 1 -name '*.framework')
fi
"${SIGN[@]}" "$HELPER_EXE"
"${SIGN[@]}" "$APP"
# WHY: The hardened runtime loads Sparkle only when both share an Apple Team ID. A self-signed certificate has none,
# so the app would crash at launch on every Mac with System Integrity Protection on. Developer ID builds keep the check.
if [[ "$(codesign -dvv "$APP" 2>&1)" == *"TeamIdentifier=not set"* ]]; then
  "${SIGN[@]}" --entitlements packaging/community.entitlements "$APP"
fi

log "Verifying signature"
codesign --verify --deep --strict --verbose=2 "$APP"
if [[ -n "${GLOSSA_SPARKLE_PUBLIC_KEY:-}" ]]; then
  signer="$(codesign -dvv "$APP" 2>&1)"
  if grep -q '^Authority=Developer ID Application:' <<< "$signer"; then
    [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]] \
      || die "Set the full Developer ID Application identity name to enable timestamping and notarization."
  elif [[ "${GLOSSA_NOTARIZE:-}" == 1 ]]; then
    die "The release build was not signed with Developer ID Application."
  fi
fi

printf '%s\n' "$ROOT/$APP"
