#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
upload=1
if [[ "${1:-}" == "--dry-run" ]]; then
  upload=0
  shift
fi
tag="${1:-}"
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "usage: scripts/release-community.sh [--dry-run] vX.Y.Z [extra-asset...]" >&2
  exit 64
fi
shift
: "${GLOSSA_RELEASE_REPOSITORY:?Set GLOSSA_RELEASE_REPOSITORY to the public GitHub owner/repository}"
for asset in "$@"; do
  [[ -f "$asset" ]] || { echo "Missing extra asset: $asset" >&2; exit 1; }
done

# WHY: The build reads the working tree, while the release names a commit.
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Commit or remove local changes first. The release must match one commit." >&2
  exit 1
fi
commit="$(git rev-parse HEAD)"
if (( upload )); then
  if [[ "$(git ls-remote origin HEAD | cut -f 1)" != "$commit" ]]; then
    echo "Push this commit to the default branch first." >&2
    exit 1
  fi
  if gh release view "$tag" --repo "$GLOSSA_RELEASE_REPOSITORY" >/dev/null 2>&1; then
    echo "A release or draft for $tag already exists." >&2
    exit 1
  fi
fi

swift test
scripts/prepare-community.sh "$tag"
if [[ "$(git rev-parse HEAD)" != "$commit" || -n "$(git status --porcelain)" ]]; then
  echo "The source changed during the build. Start again." >&2
  exit 1
fi

version="${tag#v}"
(cd build && shasum -a 256 -c SHA256SUMS.txt)
while read -r digest name; do
  if [[ "$name" =~ ^Glossa[0-9]+-[0-9]+\.delta$ ]]; then
    set -- "$@" "build/$name"
  fi
done < build/SHA256SUMS.txt
create=(gh release create "$tag" --repo "$GLOSSA_RELEASE_REPOSITORY" --target "$commit" --draft
  --title "Glossa $version · Community Edition / 社区版" --notes-file build/release-notes.md
  build/Glossa.dmg "build/Glossa-$version.zip" build/appcast.xml build/SHA256SUMS.txt build/glossa.rb "$@")
if (( ! upload )); then
  echo "Dry run. Nothing was uploaded. The draft command would be:"
  printf '  %s\n' "${create[@]}"
  exit 0
fi
"${create[@]}"
echo "Draft created. Review it on GitHub and publish it there. Nothing is public yet."
