#!/usr/bin/env bash
# Benchmarks TurboImage against expo-image (and optionally RN <Image>) on
# iOS with the apps/bench Release build: the iOS twin of bench-android.sh,
# with the same presets, run order and output format. Cold = no caches,
# warm = relaunched (disk cache kept).
#
# On a *simulator* (the default): it runs on the Mac's CPU, GPU and memory,
# with no device memory limit, so its timings and memory are for spotting
# differences and regressions, not for claims about iPhones.
#
# On a *physical iPhone* (pass its UDID): load times and request counts
# only. A host cannot read a phone's memory footprint or frame times; use
# Instruments for those (docs/benchmark/BENCHMARK_METHODOLOGY.md). The phone
# has no tunnel to the Mac, so the fixture server listens on every interface
# and the app is told the Mac's LAN address: both must be on one network,
# the phone unlocked, and the app allowed local-network access (Settings >
# Privacy & Security > Local Network). iOS forgets that permission when the
# app is uninstalled, so a cold run on a phone does not reinstall: the app
# empties both libraries' caches itself (`fresh=1`). On a simulator a cold
# run reinstalls.
#
# Usage: scripts/bench-ios.sh [path/to/TurboImageBench.app] [udid]
# Env: LIBS, PRESETS, RUNS, CACHES as in bench-android.sh.
#      BENCH_HOST  the Mac's address as the phone sees it (device only;
#                  default: the address of the default route's interface).
# Output: tmp/bench/ios-<timestamp>.jsonl, then bench-summary.ts's tables.

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
v2_root="$(cd "${script_dir}/.." && pwd)"
products="${v2_root}/apps/bench/ios/build/Build/Products"
bundle_id="com.turboimagebench"
read -r -a libs <<< "${LIBS:-turbo expo expoMem}"
presets="${PRESETS:-}"
runs="${RUNS:-5}"
caches="${CACHES:-cold warm}"
timeout_s=120

# The first booted iPhone simulator, unless a UDID is given.
udid="${2:-$(xcrun simctl list devices booted | grep -m1 -oE 'iPhone[^(]*\(([0-9A-F-]{36})\)' | grep -oE '[0-9A-F-]{36}' || true)}"
if [[ -z "${udid}" ]]; then
  echo "FAIL: no booted iPhone simulator; boot one or pass its UDID" >&2
  exit 1
fi

# A UDID `simctl` does not know is a physical device.
# Matched in a captured string, not a pipe into `grep -q`, which pipefail
# would fail when grep exits early.
on_device=true
simulators="$(xcrun simctl list devices)"
if [[ "${simulators}" == *"${udid}"* ]]; then
  on_device=false
fi

base_query=""
if [[ "${on_device}" == true ]]; then
  app="${1:-${products}/Release-iphoneos/TurboImageBench.app}"
  host="${BENCH_HOST:-$(ipconfig getifaddr "$(route -n get default 2> /dev/null | awk '/interface:/ { print $2 }')" 2> /dev/null || true)}"
  if [[ -z "${host}" ]]; then
    echo "FAIL: could not find this Mac's network address; set BENCH_HOST" >&2
    exit 1
  fi
  # Not 8765: a loopback-only server already on that port (another bench or
  # smoke run) would be reused, and the phone could not reach it.
  export FIXTURE_SERVER_HOST=0.0.0.0 FIXTURE_SERVER_PORT=8766
  base_query="&base=http://${host}:${FIXTURE_SERVER_PORT}"
else
  app="${1:-${products}/Release-iphonesimulator/TurboImageBench.app}"
fi
if [[ ! -d "${app}" ]]; then
  echo "FAIL: no app at ${app}; build it with: bun run --filter turbo-image-bench build:ios:release" >&2
  exit 1
fi

# shellcheck source=./bench-common.sh source-path=SCRIPTDIR
source "${script_dir}/bench-common.sh"
presets="${presets:-${BENCH_ALL_PRESETS}}"
sampler_pid=""
log_pid=""
trap 'kill ${fixture_server_pid} ${sampler_pid} ${log_pid} 2> /dev/null || true' EXIT
start_fixture_server

if [[ "${on_device}" == true ]]; then
  devices_file="$(mktemp)"
  xcrun devicectl list devices --json-output "${devices_file}" > /dev/null
  # Both lookups print compact JSON, as bench-android.sh writes its device.
  device_json="$(bun -e '
import { readFileSync } from "node:fs";
const [devicesFile, udid] = process.argv.slice(1);
const { devices } = JSON.parse(readFileSync(devicesFile, "utf8")).result;
const device = devices.find((d) =>
  [d.hardwareProperties?.udid, d.identifier].includes(udid));
if (device) {
  const hardware = device.hardwareProperties ?? {};
  console.log(JSON.stringify({
    model: hardware.marketingName || (hardware.productType ?? null),
    ios: device.deviceProperties?.osVersionNumber ?? null,
    simulator: false,
  }));
}
' "${devices_file}" "${udid}")"
  rm -f "${devices_file}"
  if [[ -z "${device_json}" ]]; then
    echo "FAIL: ${udid} is neither a simulator nor a connected device" >&2
    exit 1
  fi
else
  # Runtimes are keyed like `com.apple.CoreSimulator.SimRuntime.iOS-26-2`.
  device_json="$(xcrun simctl list devices -j | bun -e '
import { readFileSync } from "node:fs";
const udid = process.argv[1];
const runtimes = JSON.parse(readFileSync(0, "utf8")).devices;
for (const [runtime, devices] of Object.entries(runtimes)) {
  for (const d of devices.filter((d) => d.udid === udid)) {
    const ios = runtime.split(".").at(-1).replaceAll("iOS-", "").replaceAll("-", ".");
    console.log(JSON.stringify({ model: d.name, ios, simulator: true }));
  }
}
' "${udid}")"
fi

out_dir="${v2_root}/tmp/bench"
mkdir -p "${out_dir}"
out="${out_dir}/ios-$(date +%Y%m%d-%H%M%S).jsonl"
samples="$(mktemp "${out_dir}/footprint-samples.XXXXXX")"
log_file="$(mktemp "${out_dir}/ios-log.XXXXXX")"

# Waits for the first app log line that contains $1 and prints it.
wait_for_log() {
  local marker="$1" line elapsed
  for ((elapsed = 0; elapsed < timeout_s * 4; elapsed++)); do
    # `devicectl --console` ends its lines with a carriage return, and its
    # output can hold bytes that make grep treat the file as binary (`-a`).
    line="$(grep -a -o "${marker}.*" "${log_file}" | head -n 1 | tr -d '\r' || true)"
    if [[ -n "${line}" ]]; then
      echo "${line}"
      return 0
    fi
    # A locked phone refuses every launch, and each would wait out the
    # timeout: stop the whole run instead of filling it with holes.
    if grep -a -q 'BSErrorCodeDescription = Locked' "${log_file}"; then
      echo "FAIL: the phone is locked; unlock it, set Auto-Lock to Never and run again" >&2
      kill $$
    fi
    sleep 0.25
  done
  return 1
}

# --- Simulator or device ---------------------------------------------------
#
# The four things that differ between `simctl` and `devicectl`.

uninstall_app() {
  if [[ "${on_device}" == true ]]; then
    xcrun devicectl device uninstall app --device "${udid}" "${bundle_id}" > /dev/null 2>&1 || true
  else
    xcrun simctl uninstall "${udid}" "${bundle_id}" 2> /dev/null || true
  fi
}

install_app() {
  if [[ "${on_device}" == true ]]; then
    xcrun devicectl device install app --device "${udid}" "${app}" > /dev/null
  else
    xcrun simctl install "${udid}" "${app}"
  fi
}

# Starts the app on $1 with its log going to ${log_file}; sets log_pid.
# `-launchURL`: App.tsx reads it through RN's Settings (`simctl openurl`
# would wait for a confirmation tap).
launch_app() {
  local url="$1"
  : > "${log_file}"
  if [[ "${on_device}" == true ]]; then
    # `--console` holds the app's stderr open until it is killed, which
    # also ends the app. OS_ACTIVITY_DT_MODE sends the unified log there.
    xcrun devicectl device process launch --device "${udid}" --terminate-existing --console \
      -e '{"OS_ACTIVITY_DT_MODE":"YES"}' "${bundle_id}" -- -launchURL "${url}" > "${log_file}" 2>&1 &
    log_pid=$!
  else
    xcrun simctl spawn "${udid}" log stream --style compact \
      --predicate 'eventMessage CONTAINS "TURBOIMAGE_BENCH"' > "${log_file}" 2>&1 &
    log_pid=$!
    xcrun simctl launch "${udid}" "${bundle_id}" -launchURL "${url}" > /dev/null
  fi
}

terminate_app() {
  if [[ "${on_device}" == true ]]; then
    # Ending the console session ends the app.
    [[ -n "${log_pid}" ]] && kill "${log_pid}" 2> /dev/null || true
  else
    xcrun simctl terminate "${udid}" "${bundle_id}" 2> /dev/null || true
  fi
}

app_pid() {
  xcrun simctl spawn "${udid}" launchctl list | awk -v id="${bundle_id}" '$3 ~ id { print $1; exit }'
}

# The app's phys_footprint in bytes (what jetsam counts on a device).
footprint_bytes() {
  footprint -p "$1" -f bytes --noCategories 2> /dev/null |
    awk '/Footprint:/ { for (i = 1; i <= NF; i++) if ($i == "Footprint:") { print $(i + 1); exit } }'
}

start_memory_sampler() {
  local pid="$1"
  : > "${samples}"
  (
    while kill -0 "${pid}" 2> /dev/null; do
      footprint_bytes "${pid}" >> "${samples}" || true
      sleep 0.5
    done
  ) &
  sampler_pid=$!
}

stop_memory_sampler() {
  local pid="$1" end_bytes
  end_bytes="$(footprint_bytes "${pid}" || true)"
  kill "${sampler_pid}" 2> /dev/null || true
  wait "${sampler_pid}" 2> /dev/null || true
  sampler_pid=""
  awk -v end="${end_bytes:-0}" '
    $1 ~ /^[0-9]+$/ { n++; if ($1 > peak) peak = $1 }
    END { printf "{\"kind\":\"footprint\",\"peakKb\":%s,\"endKb\":%s,\"samples\":%d}",
      (n ? int(peak / 1024) : "null"), (end ? int(end / 1024) : "null"), n }' "${samples}"
}

run_once() {
  local lib="$1" preset="$2" cache="$3" iteration="$4"
  local query result memory before after pid offline=false

  query="$(bench_preset_query "${preset}")"
  if [[ "${preset}" == "offline" ]]; then
    if ! bench_can_stop_server; then
      echo "SKIP: offline needs a fixture server this script started; stop the running one" >&2
      return 1
    fi
    offline=true
  fi

  terminate_app
  local fresh_query=""
  if [[ "${cache}" == "cold" ]]; then
    if [[ "${on_device}" == true ]]; then
      fresh_query="&fresh=1"
    else
      uninstall_app
      install_app
    fi
  fi

  if [[ "${offline}" == true ]]; then
    bench_stop_server
    before='{"count":0,"conditional":0,"aborted":0}'
  else
    bench_wait_server_idle
    before="$(bench_server_hits)"
  fi

  launch_app "turboimagebench://run?lib=${lib}&${query}${base_query}${fresh_query}"
  # Memory is sampled from the host, which only a simulator allows.
  if [[ "${on_device}" == false ]]; then
    pid="$(app_pid)"
    start_memory_sampler "${pid}"
  fi

  local failed=""
  if ! wait_for_log 'TURBOIMAGE_BENCH_READY' > /dev/null; then
    failed="never became ready"
  elif [[ "${offline}" == true ]]; then
    if ! wait_for_log 'TURBOIMAGE_BENCH_OFFLINE' > /dev/null; then
      failed="the images never all failed"
    fi
    start_fixture_server
  fi
  if [[ -z "${failed}" ]] && ! result="$(wait_for_log 'TURBOIMAGE_BENCH {')"; then
    failed="logged no result within ${timeout_s}s"
  fi
  memory="null"
  if [[ "${on_device}" == false ]]; then
    memory="$(stop_memory_sampler "${pid}")"
  fi
  # Read while the app is alive: ending it closes what it was still
  # downloading, which belongs to no run.
  if [[ -z "${failed}" ]]; then
    bench_wait_server_idle
    after="$(bench_server_hits)"
  fi
  # Nuke stages disk-cache writes and flushes them a second later
  # (`DataCache.flushInterval`). Ending the app with its result would lose
  # the last of them, and the warm run after it would download them again.
  sleep 2
  kill "${log_pid}" 2> /dev/null || true
  log_pid=""
  if [[ -n "${failed}" ]]; then
    [[ "${offline}" == true ]] && ! curl -s -m 1 -o /dev/null "http://127.0.0.1:${fixture_server_port}/__ping" && start_fixture_server
    echo "FAIL: ${lib} ${preset} ${cache}: ${failed}" >&2
    return 1
  fi

  printf '{"platform":"ios","device":%s,"preset":"%s","lib":"%s","cache":"%s","iteration":%s,"memory":%s,"gfx":null,"serverBefore":%s,"serverAfter":%s,"app":%s}\n' \
    "${device_json}" "${preset}" "${lib}" "${cache}" "${iteration}" "${memory}" \
    "${before}" "${after}" "${result#TURBOIMAGE_BENCH }" >> "${out}"
  echo "  ${preset} ${lib} ${cache}: done"
}

echo "device ${device_json}"
echo "writing ${out}"
# Installing over the app keeps a phone's local-network permission.
[[ "${on_device}" == true ]] || uninstall_app
install_app
for ((iteration = 1; iteration <= runs; iteration++)); do
  echo "iteration ${iteration}/${runs}"
  for preset in ${presets}; do
    bench_preset_query "${preset}" > /dev/null || {
      echo "FAIL: unknown preset ${preset}" >&2
      exit 1
    }
    read -r -a order <<< "$(bench_lib_order "${iteration}" "${libs[@]}")"
    for lib in "${order[@]}"; do
      for cache in ${caches}; do
        run_once "${lib}" "${preset}" "${cache}" "${iteration}" || true
      done
    done
  done
done
terminate_app
rm -f "${samples}" "${log_file}"

bun "${script_dir}/bench-summary.ts" "${out}"
