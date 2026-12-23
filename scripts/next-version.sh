#!/bin/bash
# Prints the version and beta number the Release workflow should ship, as
# "1.7.0 3" (#1147).
#   next-version.sh <main's MARKETING_VERSION> [requested version] [requested beta]
# One version covers a round of work, and its test builds count up inside it. So
# without a request it is main's version with the next beta number: one above the
# highest that any platform has a tag for, or 1 when none has. A new version only
# starts when it is asked for.
set -euo pipefail
version="${2:-$1}"; beta="${3:-}"
if [ -z "$beta" ]; then
  highest=$(git tag -l "v$version-beta*" "ios-v$version-beta*" "mac-v$version-beta*" \
    | sed -nE 's/^.*-beta([0-9]+)$/\1/p' | sort -n | tail -1)
  beta=$((10#${highest:-0} + 1))
fi
echo "$version $beta"
