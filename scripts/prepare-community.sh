#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:-}"
if [[ $# != 1 || ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "usage: scripts/prepare-community.sh vX.Y.Z" >&2
  exit 64
fi
: "${GLOSSA_RELEASE_REPOSITORY:?Set GLOSSA_RELEASE_REPOSITORY to the public GitHub owner/repository}"
export GLOSSA_SIGN_IDENTITY="${GLOSSA_SIGN_IDENTITY:-Glossa Self-Signed Code Signing}"
if [[ "$GLOSSA_SIGN_IDENTITY" == "-" || "$GLOSSA_SIGN_IDENTITY" == "Developer ID Application:"* ]]; then
  echo "Use the stable community certificate. See docs/release.md for notarized releases." >&2
  exit 1
fi
unset GLOSSA_NOTARIZE
export GLOSSA_ARCHS="arm64 x86_64" GLOSSA_VERSION="${tag#v}"
keys=.build/artifacts/sparkle/Sparkle/bin/generate_keys
account="${GLOSSA_UPDATE_ACCOUNT:-glossa-updates}"
if [[ ! -x "$keys" ]] || ! GLOSSA_SPARKLE_PUBLIC_KEY="$("$keys" --account "$account" -p)" || [[ -z "$GLOSSA_SPARKLE_PUBLIC_KEY" ]]; then
  echo "Build and test first. Set up the Keyling update key as described in docs/release.md." >&2
  exit 1
fi
export GLOSSA_SPARKLE_PUBLIC_KEY
# WHY: Evidence names one exact DMG, and a rebuild would produce a different one.
if [[ -z "${GLOSSA_DISTRIBUTION_EVIDENCE:-}" ]]; then
  scripts/bundle.sh
  scripts/make-dmg.sh
  git rev-parse HEAD > build/candidate-commit
elif [[ "$(cat build/candidate-commit 2>/dev/null)" != "$(git rev-parse HEAD)" ]]; then
  echo "The candidate was built from a different commit. Rebuild and collect evidence again." >&2
  exit 1
fi
"${PYTHON:-python3}" scripts/prepare-release.py "$tag" --community-account "$account"
