#!/bin/bash
# Builds the disk image for a GitHub Release from exactly what is on origin/main, checks it, and
# writes its checksum. It never publishes: the most it does is create a draft.
# Usage: Scripts/release.sh               → .build/Notched-<version>.dmg and .dmg.sha256
#        Scripts/release.sh --draft       the same, then a draft GitHub Release with both files
#        Scripts/release.sh --rehearsal   the same from any commit, → .build/rehearsal/, never uploaded
# The version is MARKETING_VERSION in project.yml.
set -euo pipefail
cd "$(dirname "$0")/.."

DRAFT=0; REHEARSAL=0
for arg in "$@"; do
  case "$arg" in
    --draft) DRAFT=1 ;;
    --rehearsal) REHEARSAL=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

refuse() { echo "release: $1" >&2; exit 1; }

[[ $DRAFT -eq 0 || $REHEARSAL -eq 0 ]] || refuse "a rehearsal is never uploaded; drop --draft or --rehearsal"

VERSION=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml)
TAG="v$VERSION"
COMMIT=$(git rev-parse HEAD)

# Run before the build and again after it, so what was built is what was checked.
check_source() {
  [[ -z $(git status --porcelain) ]] || refuse "the working tree has changes; commit or remove them first"
  [[ $(git rev-parse HEAD) == "$COMMIT" ]] || refuse "HEAD moved during the build"
}

check_source
if [[ $REHEARSAL -eq 0 ]]; then
  git fetch --quiet origin main
  [[ $COMMIT == $(git rev-parse FETCH_HEAD) ]] \
    || refuse "HEAD is not origin/main; release from there, or use --rehearsal to try the script out"
  [[ -z $(git ls-remote --tags origin "refs/tags/$TAG") ]] \
    || refuse "$TAG is already released; raise MARKETING_VERSION in project.yml"
fi
if [[ $DRAFT -eq 1 ]]; then
  gh auth status >/dev/null 2>&1 || refuse "gh is not signed in; run gh auth login"
  if gh release view "$TAG" >/dev/null 2>&1; then refuse "a release or draft for $TAG already exists on GitHub"; fi
fi

# From scratch: an incremental build can keep files that the source no longer has.
rm -rf .build/release .build/rehearsal
Scripts/package.sh --no-install
check_source

NAME="Notched-$VERSION.dmg"
OUT=.build
if [[ $REHEARSAL -eq 1 ]]; then
  # Out of the way and under another name, so it cannot be mistaken for a release.
  OUT=.build/rehearsal
  mkdir -p "$OUT"
  mv ".build/$NAME" "$OUT/Notched-$VERSION-rehearsal.dmg"
  NAME="Notched-$VERSION-rehearsal.dmg"
fi
Scripts/release-check.sh "$OUT/$NAME"
# The bare file name, so `shasum -c` works in whatever folder both files are downloaded to.
(cd "$OUT" && shasum -a 256 "$NAME" >"$NAME.sha256")

printf '\n%s, %s bytes, from %s\n' "$OUT/$NAME" "$(stat -f %z "$OUT/$NAME")" "$COMMIT"
cat "$OUT/$NAME.sha256"

if [[ $REHEARSAL -eq 1 ]]; then
  printf '\nThis was a rehearsal. Do not upload it; run Scripts/release.sh on origin/main for the real one.\n'
  exit 0
fi

if [[ $DRAFT -eq 0 ]]; then
  cat <<NEXT

Next: Scripts/release.sh --draft builds it again and creates a draft release on GitHub. Nothing is
published until you publish the draft there. CONTRIBUTING.md, Releases, has every step.
NEXT
  exit 0
fi

URL=$(gh release create "$TAG" "$OUT/$NAME" "$OUT/$NAME.sha256" --draft --target "$COMMIT" --title "Notched $VERSION" --notes-file - <<NOTES
Notched $VERSION, for Apple silicon Macs with macOS 26 or later.

## Install

1. Open \`$NAME\` and drag Notched into Applications.
2. Open Notched. macOS says it could not verify the app, because it is not notarized by Apple. Click Done.
3. In System Settings > Privacy & Security, scroll down to Security and click Open Anyway next to Notched. This is needed once.

## Check the download

With both files in the same folder:

\`\`\`bash
shasum -a 256 -c $NAME.sha256
\`\`\`

Built from $COMMIT. MIT license.
NOTES
)
cat <<NEXT

Draft created, not published: $URL

Next:
  1. Read the notes on GitHub and add what is new.
  2. Download the image from the draft with a browser, on a Mac or account that has never run
     Notched, and check that it opens and that music works (CONTRIBUTING.md, Releases).
  3. Publish it on GitHub. That creates the tag $TAG at $COMMIT.
NEXT
