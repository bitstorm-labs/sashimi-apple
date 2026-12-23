#!/bin/bash
# Resolves the project's Swift packages, trying again when a download fails.
# One package archive that timed out used to fail the whole CI or release job
# (#1107). Every job that builds runs this first; the build then finds the
# packages in DerivedData and downloads nothing.
#
#   scripts/resolve-packages.sh <scheme>
#
# Only network trouble is tried again. A wrong version, a missing file (404) or
# a changed checksum fails at once: trying again can't help, and would hide it.
# Without a network Xcode waits a minute for each of some 40 files, 14 minutes
# in all, so an attempt has a time limit. It is generous, and longer each time:
# on a busy Mac a healthy resolve has taken 223 s. What a stopped attempt has
# finished downloading stays in SwiftPM's cache for the next one. All of it
# fits in the callers' 25-minute step timeout.
set -uo pipefail

scheme=${1:?usage: resolve-packages.sh <scheme>}
# In seconds; the tests shorten them.
read -ra limits <<< "${RESOLVE_LIMITS:-300 420 600}"
read -ra pauses <<< "${RESOLVE_PAUSES:-15 60}"
attempts=${#limits[@]}
log=$(mktemp)
trap 'rm -f "$log"' EXIT

# As worded by URLSession and SwiftPM (archives), then git and curl (sources).
network='timed out|network connection was lost|could not connect to the server|server with the specified hostname could not be found|internet connection appears to be offline|secure connection to the server cannot be made'
network+='|badResponseStatusCode\((408|429|5[0-9][0-9])\)'
network+='|could not resolve host|failed to connect to|connection reset|early eof|rpc failed|unexpected disconnect|returned error: (429|5[0-9][0-9])'

for ((attempt = 1; ; attempt++)); do
  limit=${limits[attempt - 1]}
  # macOS has no `timeout`; the alarm outlives the exec and ends xcodebuild.
  perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$limit" \
    xcodebuild -resolvePackageDependencies -project Sashimi.xcodeproj -scheme "$scheme" > "$log" 2>&1
  status=$?
  cat "$log"
  if [ "$status" -eq 0 ]; then exit 0; fi

  if [ "$status" -eq 142 ]; then # 128 + SIGALRM
    echo "Stopped after $limit s."
  elif ! grep -qiE "$network" "$log"; then
    echo "::error title=Swift packages::Could not resolve the packages, and not for lack of network. Not trying again; see the log."
    exit "$status"
  fi
  if [ "$attempt" -ge "$attempts" ]; then
    echo "::error title=Swift packages::Downloading the packages failed $attempts times. See the log for which ones."
    exit "$status"
  fi
  pause=${pauses[attempt - 1]}
  echo "::warning title=Swift packages::A package download failed (attempt $attempt of $attempts). Trying again in $pause s."
  sleep "$pause"
done
