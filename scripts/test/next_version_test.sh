#!/bin/bash
# Tests for scripts/next-version.sh in a throwaway git repo.
set -euo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/next-version.sh"
repo=$(mktemp -d); trap 'rm -rf "$repo"' EXIT
cd "$repo"
git init -q; git config user.email t@t; git config user.name t
git commit -q --allow-empty -m init
fails=0
expect() { # expect <want> <description> <args...>
  local want="$1" desc="$2"; shift 2
  local got; got=$("$script" "$@")
  if [ "$got" = "$want" ]; then echo "ok   $desc"; else echo "FAIL $desc (got $got, want $want)"; fails=1; fi
}

git tag v1.7.0-beta1; git tag ios-v1.7.0-beta1; git tag mac-v1.7.0-beta1
expect "1.7.0 2" "an automatic release keeps the version and takes the next beta" 1.7.0
expect "1.7.0 2" "empty inputs, as the workflow passes them" 1.7.0 "" ""
expect "1.7.1 1" "a version on main that was never tagged starts at beta 1 (#851)" 1.7.1
git tag ios-v1.7.0-beta2
expect "1.7.0 3" "one above the highest beta of any platform" 1.7.0
git tag mac-v1.7.0-beta9; git tag mac-v1.7.0-beta10
expect "1.7.0 11" "beta 10 is above beta 9" 1.7.0
git tag v1.7.01-beta40; git tag v11.7.0-beta50; git tag v1.7.0-rc60; git tag v1.7.0-beta.1789578839
expect "1.7.0 11" "other versions' tags and other kinds of tag don't count" 1.7.0
expect "1.8.0 1" "a new version starts at beta 1" 1.7.0 1.8.0
expect "1.8.0 4" "a new version with a beta number" 1.7.0 1.8.0 4
expect "1.7.0 11" "a single-platform re-release of main's version" 1.7.0 1.7.0
expect "1.7.0 12" "a requested beta number wins" 1.7.0 "" 12

exit $fails
