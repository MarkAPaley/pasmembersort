#!/bin/bash
#
# publish-release.sh -- publishes a pasmembersort release on GitLab, with
# the same name as the publish-release.sh of myfi, OpenWP and filey. The
# work is done by "bundleme.sh --publish" (see the notes at its top): it
# tags the pushed commit, creates the GitLab release with its notes, and
# links the files committed in src/releases -- the AppImage and its
# .zsync included -- then checks the links.
#
# The release creates its tag on GitLab only. Afterwards this script
# fetches it and pushes it to the remote's other push URLs too -- the
# GitHub mirror -- so the mirror has every release tag.
#
#   bash src/publish-release.sh                # the newest version in src/releases
#   bash src/publish-release.sh 1.0.8.0        # a given version
#   bash src/publish-release.sh --dry-run      # check everything, publish nothing
#
# Needs a GitLab token with the "api" scope, as bundleme.sh describes.

set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "publish-release: $*" >&2; exit 1; }

case "${1:-}" in
  -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
esac

VERSION=""
ARGS=()
for A in "$@"; do
  case "$A" in
    --dry-run) ARGS+=("$A") ;;
    -*) die "unknown option $A (see --help)" ;;
    *) [ -z "$VERSION" ] || die "only one version, please"; VERSION="$A" ;;
  esac
done
if [ -z "$VERSION" ]; then
  VERSION="$(ls "$SRC/releases" | sed -n 's/^pasmembersort-\(.*\)-SHA256SUMS\.txt$/\1/p' |
    sort -V | tail -1)"
  [ -n "$VERSION" ] || die "no pasmembersort-<version>-SHA256SUMS.txt in $SRC/releases"
fi

# bundleme.sh is run from the folder above src, as its notes say.
cd "$SRC/.."
bash src/bundleme.sh --publish "$VERSION" ${ARGS[@]+"${ARGS[@]}"}
[ ${#ARGS[@]} -eq 0 ] || exit 0   # a dry run: no tag was made

# The tag, to the mirrors: every push URL of the branch's remote other
# than the one it fetches from (GitLab, where the release made the tag).
BRANCH="$(git -C "$SRC" symbolic-ref --short HEAD)"
REMOTE="$(git -C "$SRC" config "branch.$BRANCH.remote" || echo origin)"
FETCH_URL="$(git -C "$SRC" remote get-url "$REMOTE")"
git -C "$SRC" fetch -q "$REMOTE" "refs/tags/$VERSION:refs/tags/$VERSION" ||
  die "couldn't fetch tag $VERSION from $REMOTE"
STATUS=0
while read -r URL; do
  [ "${URL%.git}" = "${FETCH_URL%.git}" ] && continue
  if git -C "$SRC" push -q "$URL" "refs/tags/$VERSION"; then
    echo "Tag $VERSION pushed to $URL"
  else
    echo "publish-release: couldn't push tag $VERSION to $URL" >&2
    STATUS=1
  fi
done < <(git -C "$SRC" remote get-url --push --all "$REMOTE")
exit $STATUS
