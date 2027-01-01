#!/usr/bin/env bash
set -euo pipefail
caller_pwd="$PWD"
cd "$(dirname "$0")/.."
upload=1 publish=0 news="" title=""
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --dry-run) upload=0; shift ;;
    --publish) publish=1; news="${2:-}"; shift; shift || true ;;
    --title) title="${2:-}"; shift; shift || true ;;
    *) echo "Unknown option: $1" >&2; exit 64 ;;
  esac
done
tag="${1:-}"
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "usage: scripts/release-community.sh [--dry-run] [--publish /tmp/whats-new.md] [--title text] vX.Y.Z [extra-asset...]" >&2
  exit 64
fi
shift
: "${GLOSSA_RELEASE_REPOSITORY:?Set GLOSSA_RELEASE_REPOSITORY to the public GitHub owner/repository}"
if (( publish )); then
  if [[ -n "$news" && "$news" != /* ]]; then
    news="$caller_pwd/$news"
  fi
  if [[ ! -s "$news" ]]; then
    echo "Pass a file with what changed after --publish. People see it on the release page." >&2
    exit 64
  fi
fi
if (( $# )); then
  assets=()
  for asset in "$@"; do
    if [[ -n "$asset" && "$asset" != /* ]]; then
      asset="$caller_pwd/$asset"
    fi
    [[ -f "$asset" ]] || { echo "Missing extra asset: $asset" >&2; exit 1; }
    assets+=("$asset")
  done
  set -- "${assets[@]}"
fi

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

jobs="${GLOSSA_SWIFT_JOBS:-2}"
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid GLOSSA_SWIFT_JOBS='$jobs': expected an integer >= 1." >&2; exit 64; }
swift test -j "$jobs"
scripts/prepare-community.sh "$tag"
if [[ "$(git rev-parse HEAD)" != "$commit" || -n "$(git status --porcelain)" ]]; then
  echo "The source changed during the build. Start again." >&2
  exit 1
fi

version="${tag#v}"
(cd build && shasum -a 256 -c SHA256SUMS.txt)
# WHY: Defense-in-depth check that the promoted Community DMG stays unsigned right before upload.
python3 -c 'import pathlib, sys; sys.path.insert(0, "scripts"); from check_distribution import require_unsigned_dmg; require_unsigned_dmg(pathlib.Path("build/Glossa.dmg"))'
while read -r digest name; do
  if [[ "$name" =~ ^Glossa[0-9]+-[0-9]+\.delta$ ]]; then
    set -- "$@" "build/$name"
  fi
done < build/SHA256SUMS.txt
notes=build/release-notes.md
if (( publish )); then
  notes=build/release-notes-final.md
  python3 - build/release-notes.md "$news" "$notes" <<'PY'
import pathlib, sys
template, news, output = map(pathlib.Path, sys.argv[1:])
text, marker = template.read_text(encoding="utf-8"), "**Community build.**"
if text.count(marker) != 1:
    sys.exit("The release notes template changed. Update the marker in scripts/release-community.sh.")
body = news.read_text(encoding="utf-8").strip()
output.write_text(text.replace(marker, f"{body}\n\n### Installation · 安装\n\n{marker}"), encoding="utf-8")
PY
fi
create=(gh release create "$tag" --repo "$GLOSSA_RELEASE_REPOSITORY" --target "$commit" --draft
  --title "Keyling $version · ${title:-Community Edition / 社区版}" --notes-file "$notes"
  build/Glossa.dmg "build/Glossa-$version.zip" build/appcast.xml build/SHA256SUMS.txt build/glossa.rb "$@")
if (( ! upload )); then
  echo "Dry run. Nothing was uploaded. The draft command would be:"
  printf '  %s\n' "${create[@]}"
  exit 0
fi
"${create[@]}"
if (( publish )); then
  # WHY: GitHub hashes what it received. Comparing hashes takes a second, while downloading the files again takes minutes.
  uploaded="$(gh release view "$tag" --repo "$GLOSSA_RELEASE_REPOSITORY" --json assets --jq '.assets[] | "\(.digest)  \(.name)"')"
  while read -r digest name; do
    if ! grep -qxF "sha256:$digest  $name" <<< "$uploaded"; then
      echo "$name on GitHub differs from the local build. The draft stays private. Delete it and run this again." >&2
      exit 1
    fi
  done < build/SHA256SUMS.txt
  gh release edit "$tag" --repo "$GLOSSA_RELEASE_REPOSITORY" --draft=false --latest
  latest="$(gh api "repos/$GLOSSA_RELEASE_REPOSITORY/releases/latest" --jq .tag_name)"
  if [[ "$latest" != "$tag" ]]; then
    echo "$tag is public, but the download links still point to $latest. Mark $tag as latest on GitHub." >&2
    exit 1
  fi
  echo "Published $tag."
  exit 0
fi
echo "Draft created. Review it on GitHub and publish it there. Nothing is public yet."
