#!/bin/bash
# Gives a version bump whose CI failed a fresh start: the same bump on current
# main, pushed to the same branch. The push starts CI again, now with whatever
# was fixed on main since (1.6.132 waited behind a flaky test already fixed there).
#
#   scripts/refresh-bump.sh <version> <branch> <the branch's commit> [<base, default main>]
#
# A new commit on main, not a merge of main into the branch: GitHub refuses a
# token without workflow rights when a merge brings in changed workflows.
#
# Changes nothing, and fails, if the branch has moved, if somebody else put a
# commit on it, or if the base already has this version or a later one.
# PUSH_TOKEN pushes; it is never written to .git/config.
set -euo pipefail

cd "$(dirname "$0")/.."

version=$1
branch=$2
expected=$3
base=${4:-main}

stop() { echo "Not refreshing $branch: $1"; exit 1; }

git fetch -q origin "+refs/heads/$base:refs/remotes/origin/$base" "+refs/heads/$branch:refs/remotes/origin/$branch"
[ "$(git rev-parse "refs/remotes/origin/$branch")" = "$expected" ] || stop "it has moved on from $expected."
authors=$(git log --format=%an "refs/remotes/origin/$base..refs/remotes/origin/$branch" | sort -u)
[ "$authors" = "github-actions[bot]" ] || stop "it has commits from somebody else."

work=$(mktemp -d)
trap 'git worktree remove --force "$work/bump" 2>/dev/null || true; rm -rf "$work"' EXIT
git worktree add -q --detach "$work/bump" "refs/remotes/origin/$base"

current=$(grep -m1 -E '^\s*MARKETING_VERSION:' "$work/bump/project.yml" | sed -E 's/.*MARKETING_VERSION:[[:space:]]*"?([0-9.]+).*/\1/')
latest=$(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -1)
{ [ "$current" != "$version" ] && [ "$latest" = "$version" ]; } || stop "$base is already at $current."

"$work/bump/scripts/bump-version.sh" "$version" >/dev/null
"$work/bump/scripts/check-version.sh" "$version"
git -C "$work/bump" commit -q -m "chore: $version" project.yml

auth=()
if [ -n "${PUSH_TOKEN:-}" ]; then
  basic=$(printf 'x-access-token:%s' "$PUSH_TOKEN" | base64 | tr -d '\n')
  echo "::add-mask::$basic"
  auth=(-c "http.https://github.com/.extraheader=AUTHORIZATION: basic $basic")
fi
git -C "$work/bump" ${auth[@]+"${auth[@]}"} push -q --force-with-lease="refs/heads/$branch:$expected" origin "HEAD:refs/heads/$branch"
echo "Refreshed $branch: $version on $base ($(git rev-parse --short "refs/remotes/origin/$base")), now $(git -C "$work/bump" rev-parse HEAD)"
