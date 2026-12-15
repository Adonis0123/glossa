#!/bin/bash
# WHY: A maintainer's Mac with changed security settings cannot judge a build. This runs with stock tools on a clean Mac.
set -euo pipefail
if [[ $# != 2 || ! -f "$1" || "$1" != *.dmg ]]; then
  echo "usage: scripts/collect-distribution-evidence.sh Glossa-X.Y.Z.dmg evidence.plist" >&2
  exit 64
fi
dmg="$1" out="$2"
digest() { shasum -a 256 "$dmg" | cut -d' ' -f1; }
sha="$(digest)"
mount="$(mktemp -d -t glossa-evidence)"
work="$(mktemp -d -t glossa-evidence)"
cleanup() {
  diskutil eject "$mount" >/dev/null 2>&1 || true
  rmdir "$mount" 2>/dev/null || true
  rm -rf "${work:?}"
}
trap cleanup EXIT
diskutil image attach --readOnly --mountOptions nobrowse --mountPoint "$mount" "$dmg" >/dev/null
app="$mount/Glossa.app"
[[ -d "$app" ]] || { echo "No Glossa.app in the disk image." >&2; exit 1; }
policy=0
syspolicy_check distribution -j "$app" > "$work/policy" 2>/dev/null || policy=$?
gate=0
spctl --assess --type execute --raw "$app" > "$work/gate" 2>/dev/null || gate=$?
diskutil eject "$mount" >/dev/null
# WHY: The result must describe the file that was hashed, even if the path was replaced during the check.
[[ -n "$sha" && "$(digest)" == "$sha" ]] || { echo "The disk image changed during the check." >&2; exit 1; }
final="$out" out="$work/evidence.plist"
plutil -create xml1 "$out"
plutil -insert sha256 -string "$sha" "$out"
plutil -insert sip -string "$(csrutil status)" "$out"
plutil -insert gatekeeper -string "$(spctl --status 2>&1 || true)" "$out"
plutil -insert system -string "$(sw_vers -productVersion) ($(sw_vers -buildVersion))" "$out"
plutil -insert policy -data "$(base64 -i "$work/policy")" "$out"
plutil -insert policyStatus -integer "$policy" "$out"
plutil -insert gate -data "$(base64 -i "$work/gate")" "$out"
plutil -insert gateStatus -integer "$gate" "$out"
mv "$out" "$final"
echo "Wrote $final. Copy it to the release Mac. Nothing was launched or published."
