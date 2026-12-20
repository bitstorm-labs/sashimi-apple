#!/bin/bash
# Tests for scripts/bump-version.sh against a throwaway copy of project.yml.
# PATH excludes xcodegen so the script's regenerate step is skipped.
set -euo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/bump-version.sh"
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
mkdir "$dir/scripts"
cp "$script" "$dir/scripts/bump-version.sh"
cat > "$dir/project.yml" <<'YML'
targets:
  A:
    settings:
      base:
        MARKETING_VERSION: 1.6.11
        CURRENT_PROJECT_VERSION: 74
  B:
    settings:
      base:
        MARKETING_VERSION: 1.6.11
        CURRENT_PROJECT_VERSION: 1
  C:
    settings:
      base:
        MARKETING_VERSION: 1.6.11
        CURRENT_PROJECT_VERSION: 74
        SOME_MARKETING_VERSION: 1.6.11
        MARKETING_VERSION_X: 1x6x11
  D:
    settings:
      base:
        MARKETING_VERSION: 1.6.111
YML
fails=0
check() { # check <description> <command>
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=1; fi
}

(cd "$dir" && PATH=/usr/bin:/bin bash scripts/bump-version.sh patch >/dev/null)

check "all three MARKETING_VERSION lines bumped" \
  '[ "$(grep -cE "^ +MARKETING_VERSION: 1\.6\.12$" "$dir/project.yml")" = 3 ]'
check "build numbers untouched (fastlane owns them)" \
  '[ "$(grep -c "CURRENT_PROJECT_VERSION: 74" "$dir/project.yml")" = 2 ] && grep -q "CURRENT_PROJECT_VERSION: 1$" "$dir/project.yml"'
check "a longer version sharing the prefix and look-alike keys are left alone" \
  'grep -q "SOME_MARKETING_VERSION: 1.6.11$" "$dir/project.yml" && grep -q "^ *MARKETING_VERSION: 1.6.111$" "$dir/project.yml" && grep -q "MARKETING_VERSION_X: 1x6x11$" "$dir/project.yml"'

exit $fails
