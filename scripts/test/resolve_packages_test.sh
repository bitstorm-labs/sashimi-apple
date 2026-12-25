#!/bin/bash
# Tests for scripts/resolve-packages.sh with a stand-in xcodebuild.
set -euo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/resolve-packages.sh"
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
# Prints out.N on its Nth run and fails; succeeds once there is none.
cat > "$dir/xcodebuild" <<'STUB'
#!/bin/bash
n=$(($(cat "$DIR/runs") + 1)); echo "$n" > "$DIR/runs"; echo "$*" > "$DIR/args"
if grep -qs '^hang$' "$DIR/out.$n"; then exec sleep 20; fi
if grep -qs '^slow$' "$DIR/out.$n"; then sleep 1.4; exit 0; fi
if [ -f "$DIR/out.$n" ]; then cat "$DIR/out.$n" >&2; exit 74; fi
STUB
chmod +x "$dir/xcodebuild"
export DIR="$dir" PATH="$dir:$PATH" RESOLVE_LIMITS="1 2 2" RESOLVE_PAUSES="0 0"
fails=0

# expect <exit code> <runs> <text in the output> <description> <failure>...
expect() {
  local want=$1 runs=$2 text=$3 what=$4 got=0 n=0 output; shift 4
  rm -f "$dir"/out.*; echo 0 > "$dir/runs"
  for failure in "$@"; do n=$((n + 1)); echo "$failure" > "$dir/out.$n"; done
  output=$("$script" Sashimi 2>&1) || got=$?
  if [ "$got" = "$want" ] && [ "$(cat "$dir/runs")" = "$runs" ] && [[ "$output" == *"$text"* ]]; then
    echo "ok   $what"
  else
    echo "FAIL $what (exit $got, want $want; $(cat "$dir/runs") runs, want $runs)"; echo "$output"; fails=1
  fi
}

# As logged by the run that failed #1107.
timeout="failed downloading 'https://example.com/A.xcframework.zip' which is required by binary target 'A': downloadError(\"The request timed out.\")"
missing="failed downloading 'https://example.com/A.xcframework.zip' which is required by binary target 'A': badResponseStatusCode(404)"
busy="failed downloading 'https://example.com/A.xcframework.zip' which is required by binary target 'A': badResponseStatusCode(503)"
git="fatal: unable to access 'https://example.com/A.git/': Could not resolve host: example.com"
version="Failed to resolve dependencies Dependencies could not be resolved because no versions of 'nuke' match the requirement 99.0.0"
checksum="checksum of downloaded artifact of binary target 'A' (1) does not match checksum specified by the manifest (2)"

expect 0 1 "" "works the first time"
grep -q -- '-scheme Sashimi$' "$dir/args" || { echo "FAIL the scheme is passed on"; fails=1; }
expect 0 2 "attempt 1 of 3" "a timed-out download is tried again" "$timeout"
expect 0 3 "attempt 2 of 3" "a busy server, then git without a network" "$busy" "$git"
expect 0 2 "Stopped after 1 s" "an attempt that hangs is stopped and tried again" "hang"
expect 0 2 "Stopped after 1 s" "the next attempt gets longer" "hang" "slow"
expect 74 3 "failed 3 times" "gives up after the last attempt" "$timeout" "$timeout" "$timeout"
expect 74 1 "Not trying again" "a wrong version fails at once" "$version"
expect 74 1 "Not trying again" "a missing file fails at once" "$missing"
expect 74 1 "Not trying again" "a wrong checksum fails at once" "$checksum"
expect 74 2 "Not trying again" "a real error behind a timeout still shows" "$timeout" "$version"

exit $fails
