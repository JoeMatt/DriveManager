#!/bin/bash
# Used by the "Nightly release" workflow. Tags HEAD with the next version when it has commits the
# newest version tag does not, and writes tag=vX.Y.Z to $GITHUB_OUTPUT.
# BUMP is patch (default), minor or major. DRY_RUN=1 prints the decision and changes nothing.
set -euo pipefail

say() { echo "$*" >&2; }

# The newest version in the repository, wherever it was tagged, so a number is never reused.
last="$(git tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -1 || true)"
[ -n "$last" ] || last=v0.0.0
if [ "$last" != v0.0.0 ] && [ "$(git rev-list --count "$last..HEAD")" = 0 ]; then
  # A release build that failed leaves a tag with no release. Build that tag again.
  if [ -z "${DRY_RUN:-}" ] && ! gh api "repos/$GITHUB_REPOSITORY/releases/tags/$last" >/dev/null 2>&1; then
    say "$last has no published release. Starting its release build again."
    echo "tag=$last" >> "$GITHUB_OUTPUT"
    exit 0
  fi
  say "No commits since $last. Nothing to release."
  exit 0
fi

if [ -z "${DRY_RUN:-}" ]; then
  sha="$(git rev-parse HEAD)"
  passed="$(gh api "repos/$GITHUB_REPOSITORY/actions/workflows/build.yml/runs?head_sha=$sha&status=success" --jq '.total_count')"
  if [ "$passed" = 0 ]; then
    say "The Build workflow has not passed for $sha. Not releasing tonight."
    exit 0
  fi
fi

IFS=. read -r major minor patch <<<"${last#v}"
case "${BUMP:-patch}" in
  major) new="$((major + 1)).0.0" ;;
  minor) new="$major.$((minor + 1)).0" ;;
  patch) new="$major.$minor.$((patch + 1))" ;;
  *) say "Unknown BUMP: $BUMP"; exit 1 ;;
esac

say "Releasing v$new (newest tag so far: $last)."
[ -z "${DRY_RUN:-}" ] || exit 0

git tag "v$new"
git push origin "v$new"
echo "tag=v$new" >> "$GITHUB_OUTPUT"
