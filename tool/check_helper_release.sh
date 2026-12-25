#!/bin/sh
# Fails if the helper differs from the one published under its RELEASE:
# then its RELEASE has to be raised, or no machine would be offered it.
set -eu
release=$(sed -n 's/^RELEASE = "\([0-9.]*\)".*/\1/p' helper/pocket_decisions.py)
[ -n "$release" ] || { echo "The helper has no RELEASE."; exit 1; }
found=$(git ls-remote origin "refs/tags/v$release")  # on its own, so that a failure counts
if [ -z "$found" ]; then
  echo "v$release is not published yet."
  exit
fi
# In a full clone, --depth would cut off its history.
depth=
[ "$(git rev-parse --is-shallow-repository)" = false ] || depth=--depth=1
git fetch -q $depth origin "refs/tags/v$release"
if git diff --quiet FETCH_HEAD -- helper/pocket_decisions.py; then
  echo "The helper is the one of v$release."
else
  echo "The helper changed since v$release: raise its RELEASE, and helperRelease in lib/version.dart."
  exit 1
fi
