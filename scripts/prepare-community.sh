#!/usr/bin/env bash
# Prepare a community release on the maintainer's Mac. Never upload the app or its keys.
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
  echo "Build and test first. Set up the Glossa update key as described in docs/release.md." >&2
  exit 1
fi
export GLOSSA_SPARKLE_PUBLIC_KEY
scripts/bundle.sh
scripts/make-dmg.sh
scripts/make-appcast.sh --account "$account"
"${PYTHON:-python3}" scripts/prepare-release.py "$tag"
