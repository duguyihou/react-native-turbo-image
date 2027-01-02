#!/usr/bin/env bash
# On-device smoke test for the iOS example (Release, simulator).
# Reinstalls the app (cold caches), serves fixtures via fixture-server.ts,
# and reads the `TURBOIMAGE_SMOKE {...}` line the app logs.
#
# Usage: scripts/smoke-ios.sh [path/to/App.app] [simulator-udid]
# Env: SMOKE_SCREENSHOT=<png path> saves a screenshot after the run.
#      FIXTURE_SERVER_PORT=<port> serves the fixtures there (default 8765) and
#      points the app at it, so runs on different ports can overlap.
# Exit: 0 when the app reports pass=true, 1 otherwise (including timeout).

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
v2_root="$(cd "${script_dir}/.." && pwd)"
app="${1:-${v2_root}/apps/example/ios/build/Build/Products/Release-iphonesimulator/TurboImageExample.app}"
bundle_id="org.reactjs.native.example.TurboImageExample"
timeout_s=120

# shellcheck source=./assert-fresh-build.sh source-path=SCRIPTDIR
source "${script_dir}/assert-fresh-build.sh"
# The .app dir's mtime doesn't change on rebuild, so use the newer of the
# executable and the JS bundle.
newest_artifact="${app}/TurboImageExample"
if [[ "${app}/main.jsbundle" -nt "${newest_artifact}" ]]; then
  newest_artifact="${app}/main.jsbundle"
fi
assert_fresh_build "${newest_artifact}" ios "${app}.sources-sha256"

# shellcheck source=./fixture-server.sh source-path=SCRIPTDIR
source "${script_dir}/fixture-server.sh"
trap 'kill ${fixture_server_pid} 2> /dev/null || true' EXIT
start_fixture_server

# Default to the first available iPhone simulator.
# `|| true` so a no-match grep doesn't exit before the message below.
udid="${2:-$(xcrun simctl list devices available | grep -m1 -oE 'iPhone[^(]*\(([0-9A-F-]{36})\)' | grep -oE '[0-9A-F-]{36}' || true)}"
if [[ -z "${udid}" ]]; then
  echo "FAIL: no available iPhone simulator" >&2
  exit 1
fi

# shellcheck source=./simulator.sh source-path=SCRIPTDIR
source "${script_dir}/simulator.sh"
boot_simulator "${udid}"
xcrun simctl uninstall "${udid}" "${bundle_id}" 2> /dev/null || true
xcrun simctl install "${udid}" "${app}"

# Read the result from the app's stderr, not the device log. With
# OS_ACTIVITY_DT_MODE set, os_log also writes each line to stderr, and
# `--stderr` sends that to a host file opened before the app starts: no line
# is missed and the wait is a grep on the host. Polling `log show` ran a full
# log query in the simulator every 2 s (diagnosticd was the busiest process
# on the 3-core CI runner), and a `log stream` attaches some time after it
# starts, so a fast run could report before it. One file per simulator, as
# runs on different ports can overlap; kept for a failed run to be read.
mkdir -p "${v2_root}/tmp"
app_stderr="${v2_root}/tmp/smoke-ios-app-stderr-${udid}.log"
: > "${app_stderr}"

# The app opens on its Home screen; this launch argument opens the smoke test
# instead (App.tsx reads it through RN's Settings, i.e. NSUserDefaults),
# against the server started above (`base`, read by src/fixtures.ts).
# Not `simctl openurl`: iOS asks "Open in …?" first, which no one answers.
SIMCTL_CHILD_OS_ACTIVITY_DT_MODE=1 xcrun simctl launch --stderr="${app_stderr}" \
  "${udid}" "${bundle_id}" \
  -launchURL "turboimageexample://smoke?base=http://localhost:${fixture_server_port}" > /dev/null

line=""
for ((elapsed = 0; elapsed < timeout_s; elapsed += 2)); do
  line="$(grep -o -m1 'TURBOIMAGE_SMOKE .*' "${app_stderr}" || true)"
  if [[ -n "${line}" ]]; then
    break
  fi
  sleep 2
done

if [[ -z "${line}" ]]; then
  echo "FAIL: no TURBOIMAGE_SMOKE line within ${timeout_s}s" >&2
  exit 1
fi

echo "${line}"
# Optional screenshot (placeholders should show on the failing scenarios).
if [[ -n "${SMOKE_SCREENSHOT:-}" ]]; then
  xcrun simctl io "${udid}" screenshot "${SMOKE_SCREENSHOT}" > /dev/null 2>&1 || true
fi
if [[ "${line}" == *'"pass":true'* ]]; then
  echo "PASS (ios)"
else
  echo "FAIL (ios)" >&2
  # Show what reached the fixture server (only if this run started it).
  if [[ -n "${fixture_server_log}" ]]; then
    echo "last requests seen by the fixture server (${fixture_server_log}):" >&2
    tail -n 25 "${fixture_server_log}" >&2 || true
  fi
  # Save the result line, as callers often filter this script's output.
  failure_log="${v2_root}/tmp/smoke-ios-failure-$(date +%Y%m%d-%H%M%S).log"
  echo "${line}" > "${failure_log}"
  echo "result saved to ${failure_log}" >&2
  exit 1
fi
