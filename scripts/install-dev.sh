#!/usr/bin/env bash
# See docs/release.md for certificate changes, rollback and exit status 2.
# Usage: scripts/install-dev.sh [--new-cert] [--allow-disable-updates]
# Environment (optional):
#   GLOSSA_INSTALL_DIR   Where Glossa.app goes. Default: /Applications.
#   GLOSSA_ARCHS         Passed to bundle.sh. Default: this Mac's architecture only, for speed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BUILT="build/app.noindex/Glossa.app"
INSTALL_DIR="$(cd "${GLOSSA_INSTALL_DIR:-/Applications}" && pwd -P)"
DEST="$INSTALL_DIR/Glossa.app"
PROGRAM="$DEST/Contents/MacOS/Glossa"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)"
if [[ -L "$DEST" ]] || { [[ -e "$DEST" ]] &&
    [[ "$(plutil -extract CFBundleIdentifier raw "$DEST/Contents/Info.plist" 2>/dev/null)" != "$BUNDLE_ID" ]]; }; then
  echo "error: unexpected installation target. Nothing was changed." >&2
  exit 1
fi
NEW_CERT=0
ALLOW_DISABLE_UPDATES=0
for arg in "$@"; do
  case "$arg" in
    --new-cert) NEW_CERT=1 ;;
    --allow-disable-updates) ALLOW_DISABLE_UPDATES=1 ;;
    *) echo "usage: scripts/install-dev.sh [--new-cert] [--allow-disable-updates]" >&2; exit 64 ;;
  esac
done

plist_raw() { plutil -extract "$2" raw "$1" 2>/dev/null || true; }
installed_ed_key=""
if [[ -f "$DEST/Contents/Info.plist" ]]; then
  installed_ed_key="$(plist_raw "$DEST/Contents/Info.plist" SUPublicEDKey)"
fi
if (( ! ALLOW_DISABLE_UPDATES )) && [[ -z "${GLOSSA_SPARKLE_PUBLIC_KEY:-}" && -n "$installed_ed_key" ]]; then
  export GLOSSA_SPARKLE_PUBLIC_KEY="$installed_ed_key"
  if [[ -z "${GLOSSA_RELEASE_REPOSITORY:-}" ]]; then
    installed_feed="$(plist_raw "$DEST/Contents/Info.plist" SUFeedURL)"
    if [[ "$installed_feed" =~ ^https://github\.com/([A-Za-z0-9-]+/[A-Za-z0-9_][A-Za-z0-9._-]*)/releases/ ]]; then
      export GLOSSA_RELEASE_REPOSITORY="${BASH_REMATCH[1]}"
    elif [[ -f ".agents/macos-app.json" ]]; then
      cfg_repo="$(python3 -c 'import json; print(json.load(open(".agents/macos-app.json")).get("app", {}).get("repository", ""))' 2>/dev/null || true)"
      if [[ -n "$cfg_repo" ]]; then
        export GLOSSA_RELEASE_REPOSITORY="$cfg_repo"
      fi
    fi
  fi
  echo "==> Inheriting Sparkle update config from $DEST"
fi

GLOSSA_ARCHS="${GLOSSA_ARCHS:-$(uname -m)}" scripts/bundle.sh

SIGNATURE="$(codesign -dvv "$BUILT" 2>&1)"
if [[ "$SIGNATURE" != *$'\nAuthority='* ]]; then
  echo "error: $BUILT is signed ad-hoc (GLOSSA_SIGN_IDENTITY=-). Unset it so bundle.sh signs with the" >&2
  echo "       Glossa certificate, then run this again. Nothing was installed." >&2
  exit 1
fi

# WHY: Check the signer before stopping the app. Changing it can invalidate existing grants.
designated() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^designated => //p'; }
if [[ -d "$DEST" ]] && (( ! NEW_CERT )); then
  INSTALLED="$(designated "$DEST")"
  if [[ -z "$INSTALLED" ]] || ! codesign --verify -R="$INSTALLED" "$BUILT" 2>/dev/null; then
    echo "error: this build is signed with a different certificate than $DEST." >&2
    echo "       Installing it makes macOS ask for Accessibility and Screen Recording again." >&2
    echo "       Run scripts/install-dev.sh --new-cert to install it anyway. Nothing was installed." >&2
    exit 1
  fi
fi
if (( ! ALLOW_DISABLE_UPDATES )) && [[ -n "$installed_ed_key" ]]; then
  built_ed_key="$(plist_raw "$BUILT/Contents/Info.plist" SUPublicEDKey)"
  built_feed="$(plist_raw "$BUILT/Contents/Info.plist" SUFeedURL)"
  if [[ -z "$built_ed_key" || -z "$built_feed" ]]; then
    echo "error: this build omits Sparkle update config (SUPublicEDKey/SUFeedURL) that $DEST currently has." >&2
    echo "       Set GLOSSA_SPARKLE_PUBLIC_KEY and GLOSSA_RELEASE_REPOSITORY (or pass --allow-disable-updates). Nothing was installed." >&2
    exit 1
  fi
  if [[ "$built_ed_key" != "$installed_ed_key" ]] && (( ! NEW_CERT )); then
    echo "error: SUPublicEDKey changed relative to $DEST. Pass --new-cert only if rotating update keys intentionally. Nothing was installed." >&2
    exit 1
  fi
fi

installed_pid() {
  ps -axo pid=,ppid=,comm= | while read -r pid parent exe; do
    if [[ "$exe" == "$PROGRAM" ]]; then printf '%s %s\n' "$pid" "$parent"; fi
  done
}
# WHY: A terminal or IDE may own a development process.
checked_pid() {
  local pid exe running processes
  processes="$(ps -axo pid=,comm=)" || return 1
  while read -r pid exe; do
    if [[ "$exe" != "$PROGRAM" && "$exe" == */Glossa ]]; then
      echo "error: another copy of Keyling is running (pid $pid). Nothing was stopped." >&2
      return 1
    fi
  done <<< "$processes"
  running="$(installed_pid)" || return 1
  if [[ -n "$running" && ! "$running" =~ ^[0-9]+\ 1$ ]]; then
    echo "error: expected a single independently launched Keyling. Nothing was stopped." >&2
    return 1
  fi
  printf '%s' "$running"
}

running="$(checked_pid)"
# WHY: Staging on the destination volume allows a rename without exposing a partial copy.
STAGE="$(mktemp -d "$INSTALL_DIR/.glossa-XXXXXXXX")"
STAGED="$STAGE/next.noindex/Glossa.app"
PREVIOUS="$STAGE/previous.noindex/Glossa.app"
backup="build/rollback.noindex/$(basename "$STAGE")"
stopped=0
recover() {
  local result=$?
  trap - EXIT
  if [[ -d "$PREVIOUS" && ! -e "$DEST" ]]; then
    mv "$PREVIOUS" "$DEST" || { echo "error: restore the previous app from $PREVIOUS" >&2; exit 1; }
  fi
  if (( stopped )) && [[ -d "$DEST" && ! -e "$PREVIOUS" ]] && [[ -z "$(installed_pid)" ]]; then
    /usr/bin/open -g "$DEST" || echo "error: could not reopen $DEST" >&2
  fi
  # WHY: Failed bundles must stay out of Applications and Spotlight.
  if [[ -d "$STAGE" ]]; then
    mkdir -p "$backup"
    mv "$STAGE" "$backup/staging.noindex"
    echo "Build files kept in $backup/staging.noindex" >&2
  fi
  exit "$result"
}
trap recover EXIT
mkdir -p "$STAGE"/{next,previous}.noindex
ditto "$BUILT" "$STAGED"
codesign --verify --deep --strict -R="$(designated "$BUILT")" "$STAGED"
[[ "$(plutil -extract CFBundleIdentifier raw "$STAGED/Contents/Info.plist")" == "$BUNDLE_ID" ]]
[[ -x "$STAGED/Contents/MacOS/Glossa" ]]
current="$(checked_pid)"
[[ "$current" == "$running" ]] || { echo "error: the running Keyling app changed during staging." >&2; exit 1; }

if [[ -n "$running" ]]; then
  pid="${running%% *}"
  [[ "$(installed_pid)" == "$running" ]] || exit 1
  echo "==> Stopping installed Keyling (pid $pid)"
  kill -TERM "$pid"
  for _ in {1..50}; do
    [[ -z "$(installed_pid)" ]] && break
    sleep 0.1
  done
  if [[ -n "$(installed_pid)" ]]; then
    echo "error: Keyling did not quit. Keeping the installed version." >&2
    exit 1
  fi
  stopped=1
fi

echo "==> Installing $DEST"
if [[ -d "$DEST" ]]; then mv "$DEST" "$PREVIOUS"; fi
mv "$STAGED" "$DEST"
verify_launch() {
  local started
  /usr/bin/open -n -g "$DEST" || return 1
  for _ in {1..50}; do
    started="$(installed_pid)" || return 1
    [[ -n "$started" ]] && break
    sleep 0.1
  done
  [[ "$started" =~ ^[0-9]+\ 1$ ]] || return 1
  # WHY: A crashing process can survive the first poll.
  sleep 2
  [[ "$(installed_pid)" == "$started" ]]
}
if ! verify_launch; then
  echo "error: could not verify a single independently launched Keyling." >&2
  if alive="$(installed_pid)" && [[ -z "$alive" ]]; then mv "$DEST" "$STAGED"; fi
  exit 1
fi
stopped=0
if [[ -d "$PREVIOUS" ]]; then
  mkdir -p "$backup"
  mv "$PREVIOUS" "$backup/Glossa.app"
  echo "==> Previous app saved in $backup"
fi
rmdir "$STAGE/next.noindex" "$STAGE/previous.noindex" "$STAGE"
trap - EXIT

# WHY: Reading grants requires Full Disk Access. An unreadable database leaves the result unknown.
TCC_DB="/Library/Application Support/com.apple.TCC/TCC.db"
check_grant() {
  local name="$1" service="$2" row requirement
  if ! row="$(sqlite3 -readonly "$TCC_DB" \
      "select auth_value, hex(csreq) from access where service = '$service' and client = '$BUNDLE_ID' and client_type = 0;" 2>/dev/null)"; then
    echo "    $name: unknown (check Settings → Setup Guide in Keyling)"
    return
  fi
  if [[ -z "$row" ]]; then
    echo "    $name: not granted yet"
    MISSING+=("$name")
    return
  fi
  requirement="$(printf '%s' "${row#*|}" | xxd -r -p | csreq -r - -t 2>/dev/null || true)"
  if [[ -n "$requirement" ]] && ! codesign --verify -R="$requirement" "$DEST" 2>/dev/null; then
    echo "    $name: permission does not match the installed signature"
    MISSING+=("$name")
  elif [[ "${row%%|*}" != 2 ]]; then
    echo "    $name: turned off in System Settings"
    MISSING+=("$name")
  else
    echo "    $name: granted"
  fi
}
MISSING=()
echo "==> Permissions"
check_grant Accessibility kTCCServiceAccessibility
check_grant "Screen Recording" kTCCServiceScreenCapture

echo "==> Keyling is running from $DEST"
if (( ${#MISSING[@]} > 0 )); then
  printf 'ACTION NEEDED: open Keyling in the menu bar, choose Settings → Setup Guide and grant %s.\n' \
    "$(IFS=,; names="${MISSING[*]}"; echo "${names//,/ and }")"
  exit 2
fi
