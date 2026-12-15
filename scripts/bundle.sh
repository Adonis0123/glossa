#!/usr/bin/env bash
# Builds build/app.noindex/Glossa.app from the Swift package. Xcode is not required.
#
# Environment (all optional):
#   GLOSSA_VERSION              Marketing version (CFBundleShortVersionString). Default: latest tag via
#                               `git describe --tags`, without the leading "v"; 0.0.0 if there is no tag.
#   GLOSSA_BUILD                Build number (CFBundleVersion). The first public build is 67.
#   GLOSSA_SIGN_IDENTITY        codesign identity (name or SHA-1). Default: "Glossa Self-Signed Code Signing",
#                               so Accessibility and Screen Recording grants survive rebuilds; the build stops
#                               if it is not in the keychain. "-" signs ad-hoc as a separate app,
#                               io.github.adonis0123.glossa.adhoc named "Glossa (ad-hoc)": macOS ties an
#                               ad-hoc app's grants to its code hash, so sharing Glossa's identifier would
#                               break Glossa's own grants. That copy asks for permissions after every rebuild.
#   GLOSSA_SPARKLE_PUBLIC_KEY   Sparkle EdDSA public key for SUPublicEDKey. If unset, the key is removed
#                               and the build cannot install updates.
#   GLOSSA_RELEASE_REPOSITORY   Required with a key, GitHub owner and repository for the signed feed.
#   GLOSSA_ARCHS                Space-separated architectures. Default: "arm64 x86_64" (universal),
#                               falling back to the host architecture if the universal build fails.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Glossa"
# Spotlight skips *.noindex folders, so this copy never shows next to /Applications/Glossa.app.
APP="build/app.noindex/$APP_NAME.app"
CONTENTS="$APP/Contents"
DEFAULT_IDENTITY="Glossa Self-Signed Code Signing"
SIGN_IDENTITY="${GLOSSA_SIGN_IDENTITY:-$DEFAULT_IDENTITY}"

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# The certificate is self-signed, so it is never "valid" to macOS; list without -v to find it.
# The identity may be a name or a SHA-1, so match either column.
if [[ "$SIGN_IDENTITY" != "-" ]] && ! security find-identity -p codesigning 2>/dev/null | grep -qiF -- "$SIGN_IDENTITY"; then
  die "Code signing identity unavailable. Set GLOSSA_SIGN_IDENTITY to an existing code-signing certificate,
       or follow Local development in docs/release.md to create and import one. No app was replaced."
fi

# --- Version ---------------------------------------------------------------
if [[ -n "${GLOSSA_VERSION:-}" ]]; then
  VERSION="${GLOSSA_VERSION#v}"
else
  VERSION="$(git describe --tags --abbrev=0 2>/dev/null || true)"
  VERSION="${VERSION#v}"
  VERSION="${VERSION:-0.0.0}"
fi
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] \
  || die "version '$VERSION' must look like 1.2.3 (set GLOSSA_VERSION or tag vX.Y.Z)"
# Continue from the last development build. Sparkle compares CFBundleVersion.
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

# --- Build -----------------------------------------------------------------
read -r -a ARCHS <<< "${GLOSSA_ARCHS:-arm64 x86_64}"
arch_flags() { local a; for a in "$@"; do printf -- '--arch\n%s\n' "$a"; done; }

build() {
  local flags=()
  local line
  while IFS= read -r line; do flags+=("$line"); done < <(arch_flags "$@")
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

# Sparkle's binary distribution includes the notices for the libraries it embeds.
NOTICE=.build/artifacts/sparkle/Sparkle/LICENSE
[[ -s LICENSE && -s THIRD_PARTY_NOTICES.md && -s "$NOTICE" ]] || die "Missing Glossa or third-party notices. Resolve the package and rebuild."

# --- Assemble --------------------------------------------------------------
log "Assembling $APP"
[[ ! -L build && ! -L build/app.noindex && ! -L "$APP" ]] || die "refusing a linked build destination"
if [[ -e "$APP" ]]; then
  [[ -d "$APP" && -x /usr/bin/trash ]] || die "move the previous build out of $APP first"
  /usr/bin/trash "$APP"
fi
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$CONTENTS/Frameworks"
cp "$BIN_DIR/$APP_NAME" "$CONTENTS/MacOS/$APP_NAME"
mkdir -p "$CONTENTS/Resources/Licenses"
cp LICENSE "$CONTENTS/Resources/Licenses/Glossa.txt"
cp THIRD_PARTY_NOTICES.md "$CONTENTS/Resources/Licenses/ThirdParty.txt"
cp "$NOTICE" "$CONTENTS/Resources/Licenses/Sparkle.txt"

PLIST="$CONTENTS/Info.plist"
cp Resources/Info.plist "$PLIST"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$PLIST"
plutil -replace CFBundleVersion -string "$BUILD" "$PLIST"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$PLIST")"
  plutil -replace CFBundleIdentifier -string "$BUNDLE_ID.adhoc" "$PLIST"
  plutil -replace CFBundleName -string "$APP_NAME (ad-hoc)" "$PLIST"
  plutil -replace CFBundleDisplayName -string "$APP_NAME (ad-hoc)" "$PLIST"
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

# Other files in Resources/ (icons, assets) go to Contents/Resources.
find Resources -mindepth 1 -maxdepth 1 ! -name Info.plist ! -name '.*' -exec cp -R {} "$CONTENTS/Resources/" \;

# SwiftPM resource bundles. Put them in Contents/Resources: anything at the bundle root
# breaks code signing, so code must look them up via Bundle.main.resourceURL.
find "$BIN_DIR" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$CONTENTS/Resources/" \;

# Binary-target frameworks (e.g. Sparkle) go to Contents/Frameworks.
for dir in "$BIN_DIR" "$BIN_DIR/PackageFrameworks"; do
  [[ -d "$dir" ]] || continue
  while IFS= read -r fw; do
    ditto "$fw" "$CONTENTS/Frameworks/$(basename "$fw")"
  done < <(find "$dir" -maxdepth 1 -name '*.framework')
done
if [[ -z "$(ls -A "$CONTENTS/Frameworks")" ]]; then
  rmdir "$CONTENTS/Frameworks"
fi

# Let the executable find embedded frameworks and drop toolchain paths from the build machine.
EXE="$CONTENTS/MacOS/$APP_NAME"
RPATHS="$(otool -l "$EXE" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }' | sort -u)"
while IFS= read -r rpath; do
  case "$rpath" in
    /Library/Developer/*|/Applications/Xcode*) install_name_tool -delete_rpath "$rpath" "$EXE" 2>/dev/null || true ;;
  esac
done <<< "$RPATHS"
if ! grep -qx '@executable_path/../Frameworks' <<< "$RPATHS"; then
  install_name_tool -add_rpath '@executable_path/../Frameworks' "$EXE"
fi

# SwiftPM embeds local object paths in debug symbols, even in a release build.
# Strip only the staged executable. Leave the developer's original symbols intact.
xcrun strip -S "$EXE"
if LC_ALL=C grep -aF -- "$ROOT/" "$EXE" >/dev/null; then
  die "The staged executable still contains source paths."
fi

# --- Sign ------------------------------------------------------------------
# Inside out, never --deep (Apple and Sparkle both advise against signing with --deep).
SIGN=(codesign --force --sign "$SIGN_IDENTITY" --options runtime)
if [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]]; then SIGN+=(--timestamp); fi
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  log "Signing ad-hoc as $BUNDLE_ID.adhoc, a separate app from Glossa"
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
"${SIGN[@]}" "$APP"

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
